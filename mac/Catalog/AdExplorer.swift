import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension Video {
    var isConfirmedAd: Bool {
        ContentClassifier.isConfirmedAd(title: title, hashtags: hashtags, localMedia: localMedia)
    }

    var isSuspectLowEngagement: Bool {
        ContentClassifier.isSuspectLowEngagement(
            metrics: metrics,
            isConfirmedAd: isConfirmedAd,
            adOverride: adOverrideState
        )
    }

    var isLikelyAd: Bool {
        ContentClassifier.isLikelyAd(adOverride: adOverrideState, isConfirmedAd: isConfirmedAd)
    }
}

enum AdTopics {
    private static func topics(of ad: Video) -> [String] {
        [ad.topic].compactMap { $0 } + ad.windowMemberships.filter { $0.status != .dropped }.map(\.term)
    }

    static func choices(in ads: [Video]) -> [String] {
        ads.flatMap(topics).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.sorted().uniqued(by: AnalyticsCore.normalizedTerm)
    }

    static func ads(_ ads: [Video], matching selected: String?) -> [Video] {
        guard let selected else { return ads }
        let key = AnalyticsCore.normalizedTerm(selected)
        return ads.filter { ad in topics(of: ad).contains { AnalyticsCore.normalizedTerm($0) == key } }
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

enum AdExplorerStatus: Equatable, Sendable {
    case idle
    case busy(String)
    case succeeded(String)
    case partial(message: String, warning: String)
    case failed(String)

    var isBusy: Bool {
        if case .busy = self { true } else { false }
    }
}

/// Testable `@MainActor` coordinator for `AdExplorerView` downloads and status transitions.
@MainActor
@Observable
final class AdExplorerCoordinator {
    var status: AdExplorerStatus = .idle
    @ObservationIgnored private var activeTask: Task<Void, Never>?

    @discardableResult
    func runOperation(
        activity: String,
        work: @escaping @MainActor () async -> AdExplorerStatus
    ) -> Task<Void, Never>? {
        guard !status.isBusy else { return nil }
        status = .busy(activity)
        let task = Task { [weak self] in
            let finalStatus = await work()
            guard !Task.isCancelled, let self else { return }
            self.activeTask = nil
            self.status = finalStatus
        }
        activeTask = task
        return task
    }

    func updateActivity(_ label: String) {
        if status.isBusy {
            status = .busy(label)
        }
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        if status.isBusy {
            status = .idle
        }
    }
}

struct AdExplorerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let library: Library
    @Binding var platformFilter: Platform
    @Binding var selectedTopic: String?
    let onDownloadAd: (String, String?, String?, CreatorHandle?) async throws -> String
    let onAttachMovie: (PostKey, URL) -> Void
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onReconcileLesson: @MainActor (PostKey) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int
    let onSetTracking: (CreatorHandle, Platform, Bool, Bool) async throws -> Void
    let onSetAdOverride: (Video, AdOverrideState) async throws -> Void

    @State private var sessionProfiles: [ResearchSessionProfile] = ResearchSessionStore.loadProfiles()
    @State private var activeSessionID: String? = ResearchSessionStore.activeProfileID(for: .tiktok)
    @State private var dataScope: SessionDataScope = .anonymous
    @State private var showSessionSheet = false
    @State private var selectedBrand: String?
    @State private var selectedFormat: String?
    @State private var generatedBrief: CreativeBrief?
    @State private var downloadFilter: DownloadFilter = .all
    @State private var outliersOnly = false
    @State private var sort: AdSort = .views
    @State private var selectedID: PostKey?
    @State private var chosen = Set<PostKey>()
    @State private var cookieFilePath: String = UserDefaults.standard.string(forKey: "SMAnalysis.tiktokAuthFile") ?? ""
    @State private var coordinator = AdExplorerCoordinator()
    @State private var showDirectURLSheet = false
    @State private var directURL = ""
    @State private var directTopic = ""

    private var busy: Bool { coordinator.status.isBusy }

    private var platformProfiles: [ResearchSessionProfile] {
        sessionProfiles.filter { $0.platform == platformFilter }
    }

    private var activeSessionProfile: ResearchSessionProfile? {
        guard let id = activeSessionID else { return nil }
        return platformProfiles.first { $0.id == id }
    }

    private var allAds: [Video] {
        library.videos.filter { $0.matchesInAnySession(\.isLikelyAd) }
    }

    private var platformCandidates: [Video] {
        library.videos.filter { $0.platform == platformFilter }
    }

    private var platformAds: [Video] {
        library.videos.filter { $0.platform == platformFilter }
            .compactMap { $0.projected(in: dataScope) }
            .filter(\.isLikelyAd)
    }

    private var topics: [String] {
        AdTopics.choices(in: platformAds)
    }

    private var brands: [String] {
        Array(Set(platformAds.compactMap(\.brand).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }

    private var formats: [String] {
        Array(Set(platformAds.compactMap(\.marketingFormat).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }

    private var topicScopedAds: [Video] {
        AdTopics.ads(platformAds, matching: selectedTopic)
    }

    private var adOutliers: [PostKey: PostOutlierSummary] {
        CohortOutlierDetector.detect(in: topicScopedAds.map {
            OutlierMetricItem(id: $0.postKey, video: $0)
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
                video.marketingFormat?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(format) == .orderedSame
            } ?? true
            return downloadMatches && outlierMatches && brandMatches && formatMatches
        }
        switch sort {
        case .views: return filtered.sorted { ($0.views ?? -1) > ($1.views ?? -1) }
        case .velocity: return AnalyticsCore.rankedByVelocity(filtered, now: Date())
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

    private func resolvedDownloadAuthPath(for ad: Video) -> String? {
        if ad.platform == platformFilter,
           let profile = activeSessionProfile,
           profile.isFileReadable() {
            return profile.authFilePath
        }
        let resolved = ResearchSessionStore.resolveSession(
            forPlatform: ad.platform,
            term: ad.topic ?? selectedTopic,
            creatorID: ad.creatorId
        )
        if let path = resolved.readableCookieFilePath {
            return path
        }
        if ad.platform == .tiktok, !cookieFilePath.isEmpty, FileManager.default.isReadableFile(atPath: cookieFilePath) {
            return cookieFilePath
        }
        return nil
    }

    private func downloadAuthPath(for platform: Platform) -> String? {
        if let profile = activeSessionProfile, profile.platform == platform, profile.isFileReadable() {
            return profile.authFilePath
        }
        if let path = ResearchSessionStore.resolveSession(forPlatform: platform, term: selectedTopic).readableCookieFilePath {
            return path
        }
        if platform == .tiktok && !cookieFilePath.isEmpty && FileManager.default.isReadableFile(atPath: cookieFilePath) {
            return cookieFilePath
        }
        return nil
    }

    private var hasCookieFile: Bool {
        downloadAuthPath(for: platformFilter) != nil
    }

    var body: some View {
        let assignedNames = [ResearchSessionStore.resolveProfile(forPlatform: platformFilter, term: selectedTopic).profile?.name].compactMap { $0 }
        VStack(alignment: .leading, spacing: 0) {
            DataSourceBanner(
                scope: $dataScope,
                videos: platformCandidates,
                assignedAccountNames: assignedNames, matching: { video, _ in video.isLikelyAd }
            )
            SwissHairline()
            headerBar
            SwissHairline()
            gridArea
        }
        .onAppear {
            dataScope = SessionDataScope.preferredScope(forPlatform: platformFilter, term: selectedTopic, videos: platformCandidates, matching: { video, _ in video.isLikelyAd })
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(SwissColor.canvas)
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
                    onReconcileLesson: onReconcileLesson,
                    onSaveComments: onSaveComments,
                    onSetTracking: { content, ads in
                        try await onSetTracking(ad.handle, ad.platform, content, ads)
                    },
                    onSetAdOverride: { state in
                        try await onSetAdOverride(ad, state)
                    }
                )
                .id(ad.postKey)
                .inspectorColumnWidth(min: 260, ideal: 310, max: 380)
            }
        }
        .onChange(of: platformFilter) { _, newPlatform in
            activeSessionID = ResearchSessionStore.activeProfileID(for: newPlatform)
            if let topic = selectedTopic {
                selectedTopic = topics.first { AnalyticsCore.normalizedTerm($0) == AnalyticsCore.normalizedTerm(topic) }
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
                activeProfileID: $activeSessionID,
                suggestedKeyword: selectedTopic ?? ""
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: ResearchSessionStore.didChangeNotification)) { _ in
            sessionProfiles = ResearchSessionStore.loadProfiles()
            activeSessionID = ResearchSessionStore.activeProfileID(for: platformFilter)
        }
        .sheet(item: $generatedBrief) { brief in
            CreativeBriefSheet(brief: brief)
        }
        .onDisappear {
            coordinator.cancel()
        }
    }

    private var headerBar: some View {
        let tiktokCount = allAds.filter { $0.platform == .tiktok }.count
        let youtubeCount = allAds.filter { $0.platform == .youtube }.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("CREATIVE INTELLIGENCE")
                    Text("Ad Explorer")
                        .font(SwissFont.displayTitle)
                        .tracking(-0.5)
                        .foregroundStyle(SwissColor.ink)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button("Brief") { generateBrief() }
                        .buttonStyle(SwissOutlineButtonStyle())
                        .disabled(visibleAds.isEmpty || busy)

                    Button(hasCookieFile ? URL(fileURLWithPath: cookieFilePath).lastPathComponent : "Cookie File") {
                        pickCookieFile()
                    }
                    .buttonStyle(SwissOutlineButtonStyle())
                    .help(hasCookieFile ? "Cookie file: \(cookieFilePath)" : "Select your TikTok session cookie file for downloads")

                    Button("Add URL") {
                        directURL = ""
                        directTopic = selectedTopic ?? ""
                        showDirectURLSheet = true
                    }
                    .buttonStyle(SwissOutlineButtonStyle())

                    Button(chosen.isEmpty ? "Download" : "Download (\(chosen.count))") {
                        downloadSelection()
                    }
                    .buttonStyle(SwissPrimaryButtonStyle())
                    .disabled(chosen.isEmpty || busy)
                }
            }

            HStack(alignment: .bottom, spacing: 16) {
                SwissUnderlineTabs(
                    items: [
                        SwissUnderlineTabItem(Platform.tiktok, label: "TikTok", count: tiktokCount),
                        SwissUnderlineTabItem(Platform.youtube, label: "YouTube", count: youtubeCount),
                    ],
                    selection: $platformFilter
                )

                Spacer()

                HStack(spacing: 8) {
                    ResearchSessionMenu(
                        platform: platformFilter,
                        profiles: sessionProfiles,
                        activeProfileID: $activeSessionID,
                        onManage: { showSessionSheet = true }
                    )
                }
                .padding(.bottom, 4)
            }

            SwissHairline()

            SwissFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                Picker("Search term", selection: Binding(
                    get: { selectedTopic.map(AnalyticsCore.normalizedTerm) },
                    set: { key in selectedTopic = topics.first { AnalyticsCore.normalizedTerm($0) == key } }
                )) {
                    Text("All terms").tag(String?.none)
                    ForEach(topics, id: \.self) { Text($0).tag(Optional(AnalyticsCore.normalizedTerm($0))) }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 145)

                if !brands.isEmpty {
                    Picker("Brand", selection: $selectedBrand) {
                        Text("All brands").tag(String?.none)
                        ForEach(brands, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 130)
                }

                if !formats.isEmpty {
                    Picker("Format", selection: $selectedFormat) {
                        Text("All formats").tag(String?.none)
                        ForEach(formats, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 135)
                }

                Picker("Status", selection: $downloadFilter) {
                    ForEach(DownloadFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 130)

                Button("Outliers (\(adOutliers.count))") {
                    outliersOnly.toggle()
                }
                .buttonStyle(SwissOutlineButtonStyle(active: outliersOnly, compact: true))

                Picker("Sort", selection: $sort) {
                    ForEach(AdSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)

                Text("\(visibleAds.count) shown · \(platformAds.filter(\.downloaded).count) saved")
                    .font(SwissFont.microTabular)
                    .foregroundStyle(SwissColor.inkSecondary)
                    .padding(.vertical, 4)
            }

            Group {
                switch coordinator.status {
                case .idle:
                    EmptyView()
                case .busy(let label):
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(label).font(SwissFont.micro).foregroundStyle(SwissColor.ink)
                    }
                    .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                case .succeeded(let message):
                    Text(message).font(SwissFont.micro).foregroundStyle(SwissColor.positive)
                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                case .partial(let message, let warning):
                    HStack(spacing: 12) {
                        Text(message).font(SwissFont.micro).foregroundStyle(SwissColor.positive)
                        Text(warning).font(SwissFont.micro).foregroundStyle(SwissColor.accent)
                    }
                    .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                case .failed(let message):
                    Text(message).font(SwissFont.micro).foregroundStyle(SwissColor.accent)
                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                }
            }
            .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: coordinator.status)
        }
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .background(SwissColor.surface)
    }

    @ViewBuilder
    private var gridArea: some View {
        if visibleAds.isEmpty {
            ContentUnavailableView {
                Label(
                    platformAds.isEmpty
                        ? "No \(platformFilter.displayName) ads in catalog yet"
                        : (outliersOnly ? "No \(platformFilter.displayName) ad outliers detected" : "No matching \(platformFilter.displayName) ads"),
                    systemImage: outliersOnly && !platformAds.isEmpty ? "flame" : "megaphone"
                )
            } description: {
                Text(platformAds.isEmpty
                    ? (platformFilter == .youtube
                        ? "No YouTube ads are saved yet. Switch to TikTok above or add YouTube ad observations to your catalog."
                        : "Import sponsored posts from Niche Explorer or click Add ad URL to download a TikTok ad directly into <search_term>/<creator>/tiktok/Ads.")
                    : (outliersOnly
                        ? "Outlier detection requires at least \(CohortOutlierDetector.minimumCohortSize) \(platformFilter.displayName) ads with engagement metrics and a breakout ≥1.8× above the peer median."
                        : "Try another search term or download status filter."))
            } actions: {
                if outliersOnly && !platformAds.isEmpty {
                    Button("Show all \(platformFilter.displayName) ads") { outliersOnly = false }
                        .buttonStyle(SwissPrimaryButtonStyle())
                } else {
                    Button("Add ad URL") {
                        directURL = ""
                        directTopic = selectedTopic ?? ""
                        showDirectURLSheet = true
                    }
                    .buttonStyle(SwissPrimaryButtonStyle())
                }
            }
        } else {
            let outliers = adOutliers
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 205, maximum: 290), spacing: 18)], spacing: 18) {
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
                                .padding(6)
                                .background(SwissColor.surface.opacity(0.92), in: Rectangle())
                                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                                .padding(8)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if let best = outlier?.best {
                                Text(best.badgeText)
                                    .font(SwissFont.kicker.monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(SwissColor.accent, in: Rectangle())
                                    .padding(8)
                                    .help(outlier?.signals.map(\.detailText).joined(separator: "\n") ?? best.detailText)
                            }
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
            }
        }
    }

    private var directURLSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download Video / Ad (TikTok or YouTube)").font(.title2.bold())
            Text("Downloads TikTok or YouTube (Shorts & Long-Form) into <media-folder>/<search_term>/<creator>/<platform>/Ads/<post_id>/source.mp4 and registers it in your catalog.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("TikTok or YouTube URL", text: $directURL, prompt: Text("https://www.tiktok.com/@creator/video/... or https://www.youtube.com/shorts/..."))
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

    private func requireTikTokAuthOrPromptSignIn() -> String? {
        if let path = downloadAuthPath(for: .tiktok) { return path }
        coordinator.status = .failed("TikTok downloads require a signed-in TikTok account (ads save automatically into your media folder's Ads subfolder). Sign in to TikTok or choose a Cookie File.")
        showSessionSheet = true
        return nil
    }

    private func pickCookieFile() {
        let panel = NSOpenPanel()
        panel.title = "Select TikTok Cookie File"
        panel.message = "Choose a TikTok session cookie file (.txt or .json) for authenticating downloads. Ads save automatically into your media folder's Ads subfolder."
        panel.prompt = "Use Cookie File"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                cookieFilePath = url.path
                UserDefaults.standard.set(url.path, forKey: "SMAnalysis.tiktokAuthFile")
            }
        }
    }

    private func chooseMovie(for ad: Video) {
        let panel = NSOpenPanel()
        panel.title = "Attach Local Video"
        panel.message = "Choose a local video file to attach to @\(ad.handle)."
        if let mediaFolder = library.mediaFolder {
            panel.directoryURL = URL(fileURLWithPath: mediaFolder, isDirectory: true)
        }
        panel.allowedContentTypes = [.movie]
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                onAttachMovie(ad.postKey, url)
            }
        }
    }

    private func downloadSingle(_ ad: Video) {
        guard !busy else { return }
        guard let url = ad.downloadURL?.absoluteString else {
            coordinator.status = .failed("Cannot construct a download URL for \(ad.postId).")
            return
        }
        let cookiePath: String?
        if ad.platform == .youtube {
            cookiePath = resolvedDownloadAuthPath(for: ad)
        } else {
            if let resolved = resolvedDownloadAuthPath(for: ad) {
                cookiePath = resolved
            } else {
                guard let ensured = requireTikTokAuthOrPromptSignIn() else { return }
                cookiePath = ensured
            }
        }
        let topic = ad.topic ?? selectedTopic
        coordinator.runOperation(activity: "Downloading @\(ad.handle)…") {
            do {
                let savedPath = try await onDownloadAd(url, topic, cookiePath, ad.handle)
                chosen.remove(ad.id)
                return .succeeded("Saved to \(savedPath)")
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    private func downloadSelection() {
        let posts = visibleAds.filter { chosen.contains($0.id) }
        guard !posts.isEmpty, !busy else { return }
        let needsFallbackTikTokCookie = posts.contains { $0.platform == .tiktok && resolvedDownloadAuthPath(for: $0) == nil }
        var fallbackTikTokCookiePath: String?
        if needsFallbackTikTokCookie {
            guard let ensured = requireTikTokAuthOrPromptSignIn() else { return }
            fallbackTikTokCookiePath = ensured
        }
        coordinator.runOperation(activity: "Starting ad downloads…") {
            var errors: [String] = []
            var savedCount = 0
            for (idx, ad) in posts.enumerated() {
                if Task.isCancelled { break }
                coordinator.updateActivity("Downloading ad \(idx + 1) of \(posts.count) · @\(ad.handle)")
                guard let url = ad.downloadURL?.absoluteString else {
                    errors.append("Cannot construct a download URL for \(ad.postId).")
                    continue
                }
                let topic = ad.topic ?? selectedTopic
                let cookiePath = resolvedDownloadAuthPath(for: ad) ?? (ad.platform == .tiktok ? fallbackTikTokCookiePath : nil)
                do {
                    _ = try await onDownloadAd(url, topic, cookiePath, ad.handle)
                    chosen.remove(ad.id)
                    savedCount += 1
                } catch {
                    errors.append("@\(ad.handle) (\(ad.postId)): \(error.localizedDescription)")
                }
            }
            let summary = "Downloaded \(savedCount) ad(s) into <search_term>/Ads."
            let errText = errors.joined(separator: "\n")
            switch (savedCount > 0, !errors.isEmpty) {
            case (true, false): return .succeeded(summary)
            case (true, true): return .partial(message: summary, warning: errText)
            case (false, true): return .failed(errText)
            case (false, false): return .idle
            }
        }
    }

    private func downloadDirectURL() {
        let url = directURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !busy else { return }
        let cookiePath: String?
        if MediaDownloadAuthHelper.isYouTubeURL(url) {
            cookiePath = downloadAuthPath(for: .youtube)
        } else {
            guard let ensured = requireTikTokAuthOrPromptSignIn() else { return }
            cookiePath = ensured
        }
        let topic = directTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        coordinator.runOperation(activity: "Downloading ad…") {
            do {
                let savedPath = try await onDownloadAd(url, topic.isEmpty ? nil : topic, cookiePath, nil)
                return .succeeded("Saved ad to \(savedPath)")
            } catch {
                return .failed(error.localizedDescription)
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
            coordinator.status = .failed("No ads available to include in a brief.")
            return
        }
        if case .failed = coordinator.status { coordinator.status = .idle }
        let outliers = adOutliers
        let refs = sourceAds.map { ad in
            BriefReferenceItem(video: ad, outlierNote: outliers[ad.id]?.best?.badgeText)
        }
        let topic = selectedTopic ?? selectedBrand ?? sourceAds.first?.topic ?? "Mobile App Ad"
        generatedBrief = CreativeBriefGenerator.instantBrief(
            topic: topic,
            platform: platformFilter.displayName,
            items: refs
        )
    }
}

struct AdTagDraft: Equatable {
    let post: PostKey
    var brand: String
    var format: String
    var hook: String
    var cta: String

    init(video: Video) {
        post = video.postKey
        brand = CreativeDeconstruction.nonblank(video.brand) ?? ""
        format = CreativeDeconstruction.nonblank(video.marketingFormat) ?? ""
        hook = CreativeDeconstruction.nonblank(video.hookType) ?? ""
        cta = CreativeDeconstruction.nonblank(video.ctaText) ?? ""
    }

    static func choices(_ suggestions: [String], saved: String?, current: String) -> [String] {
        (suggestions + [saved, current].compactMap(CreativeDeconstruction.nonblank)).uniqued()
    }

    typealias Field = WritableKeyPath<AdTagDraft, String>
    private static var fields: [Field] { [\.brand, \.format, \.hook, \.cta] }

    var trimmed: Self {
        var result = self
        for field in Self.fields {
            result[keyPath: field] = self[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    func pendingFields(from original: Self) -> [Field: String] {
        guard post == original.post else { return [:] }
        let draft = trimmed
        var pending: [Field: String] = [:]
        for field in Self.fields where draft[keyPath: field] != original[keyPath: field] {
            pending[field] = draft[keyPath: field]
        }
        return pending
    }

    func rebased(from original: Self, onto saved: Self, pending: inout [Field: String]) -> Self {
        guard post == original.post, post == saved.post else { pending.removeAll(); return saved }
        var result = saved
        let normalized = trimmed
        for field in Self.fields {
            let edit = self[keyPath: field]
            let value = normalized[keyPath: field]
            if let submitted = pending[field] {
                let acknowledged = saved[keyPath: field] == submitted
                if acknowledged { pending[field] = nil }
                if !acknowledged || value != submitted { result[keyPath: field] = edit }
            } else if value != original[keyPath: field] {
                result[keyPath: field] = edit
            }
        }
        return result
    }

}

private struct AdInspector: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let video: Video
    let outlierSummary: PostOutlierSummary?
    let tracksContent: Bool
    let tracksAds: Bool
    let busy: Bool
    let authHeader: String?
    let download: () -> Void
    let attach: () -> Void
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onReconcileLesson: @MainActor (PostKey) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int
    let onSetTracking: (Bool, Bool) async throws -> Void
    let onSetAdOverride: (AdOverrideState) async throws -> Void

    @State private var baseline: AdTagDraft?
    @State private var pendingTags: [AdTagDraft.Field: String] = [:]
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
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("AD INSPECTOR · \(video.platformLabel)")
                    Text(video.name)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                    HStack(spacing: 8) {
                        Text("@\(video.handle)")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                        Spacer()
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
                    }
                }

                SwissHairline(strong: true)

                if video.downloaded, let path = video.moviePath {
                    InlineVideoPreview(moviePath: path)
                }

                VStack(alignment: .leading, spacing: 6) {
                    if let topic = video.topic { adRow("Topic", topic) }
                    adRow("Session", video.sessionBadgeLabel)
                    adRow("Observed", checkDate(video.lastObservedAt))
                    if let date = video.publishedAt { adRow("Posted", checkDate(date)) }
                    if let days = video.daysActive {
                        adRow("Active", "\(days)d (\(video.observationCount ?? 1) checks)")
                    }
                    if let velocity = AnalyticsCore.effectiveViewsPerDay(for: video, now: Date()) {
                        adRow("Velocity", "\(SwissNumber.compact(velocity))/day")
                    }
                }

                if let signals = outlierSummary?.signals, !signals.isEmpty {
                    SwissHairline()
                    HStack(alignment: .top, spacing: 8) {
                        Rectangle().fill(SwissColor.accent).frame(width: 2)
                        VStack(alignment: .leading, spacing: 4) {
                            SwissKicker("Outlier Signals", color: SwissColor.accent)
                            ForEach(signals) { signal in
                                Text(signal.detailText)
                                    .font(SwissFont.micro)
                                    .foregroundStyle(SwissColor.inkSecondary)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                SwissHairline()

                VStack(alignment: .leading, spacing: 6) {
                    SwissKicker("Metrics")
                    ForEach([("Views", video.views), ("Likes", video.likes), ("Comments", video.comments), ("Shares", video.shares)], id: \.0) { label, count in
                        adRow(label, count?.formatted() ?? "—")
                    }
                    if let rate = video.likeRate {
                        adRow("Like rate", "\((rate * 100).formatted(.number.precision(.fractionLength(2))))%")
                    }
                    if let eng = video.metrics.engagementRate {
                        adRow("Engagement", "\((eng * 100).formatted(.number.precision(.fractionLength(2))))%")
                    }
                    if let weighted = video.metrics.weightedEngagementRate {
                        adRow("Weighted Eng.", "\((weighted * 100).formatted(.number.precision(.fractionLength(2))))%")
                            .help("(likes + 3×comments + 5×shares) ÷ views × 100%")
                    }
                }

                SwissHairline()

                VideoSnapshotTimelineCard(video: video)

                SwissHairline()

                VStack(alignment: .leading, spacing: 8) {
                    SwissKicker("Competitor & Creative Tags")
                    TextField("Competitor brand / app", text: $brandDraft)
                        .textFieldStyle(.plain)
                        .font(SwissFont.micro)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(SwissColor.canvas)
                        .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                    Picker("Format", selection: $formatDraft) {
                        Text("Unspecified").tag("")
                        ForEach(AdTagDraft.choices(CreativeDeconstructor.creativeFormats, saved: baseline?.format, current: formatDraft), id: \.self) { Text($0).tag($0) }
                    }
                    .controlSize(.small)
                    Picker("Hook type", selection: $hookDraft) {
                        Text("Unspecified").tag("")
                        ForEach(AdTagDraft.choices(CreativeDeconstructor.hookTypes, saved: baseline?.hook, current: hookDraft), id: \.self) { Text($0).tag($0) }
                    }
                    .controlSize(.small)
                    TextField("CTA text", text: $ctaDraft)
                        .textFieldStyle(.plain)
                        .font(SwissFont.micro)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(SwissColor.canvas)
                        .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                    HStack(spacing: 8) {
                        Button("Save Tags") { saveTags() }
                            .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                            .disabled(localBusy || busy || tagChanges.isEmpty)
                        Button("Deconstruct AI") { runDeconstruction() }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                            .disabled(localBusy || busy || !video.downloaded)
                    }
                }

                if let decon = video.parsedDeconstruction {
                    SwissHairline()
                    VStack(alignment: .leading, spacing: 6) {
                        SwissKicker(decon.generatedByModel ? "Deconstruction (AI)" : "Deconstruction")
                        Text(decon.hookSummary).font(SwissFont.micro).foregroundStyle(SwissColor.ink)
                        adRow("Angle", decon.marketingAngle)
                        adRow("App reveal", decon.appRevealTiming)
                        if !decon.onScreenHookText.isEmpty {
                            Text("0–3s OCR: \(decon.onScreenHookText.prefix(4).joined(separator: " · "))")
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                }

                SwissHairline()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SwissKicker("Comments & VoC (\(video.usableComments.count))")
                        Spacer()
                        Button("Mine VoC") { mineCommentsAndVoC() }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                            .disabled(localBusy || busy)
                    }
                    if let voc = vocInsights {
                        if !voc.objections.isEmpty {
                            Text("Objections").font(SwissFont.microStrong)
                            ForEach(voc.objections, id: \.self) { Text("— \($0)").font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary) }
                        }
                        if !voc.featureRequests.isEmpty {
                            Text("Feature requests").font(SwissFont.microStrong)
                            ForEach(voc.featureRequests, id: \.self) { Text("— \($0)").font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary) }
                        }
                        if !voc.verbatimPhrases.isEmpty {
                            Text("Verbatim phrases").font(SwissFont.microStrong)
                            ForEach(voc.verbatimPhrases, id: \.self) { Text("“\($0)”").font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary) }
                        }
                    } else if !video.usableComments.isEmpty {
                        ForEach(video.usableComments.prefix(4)) { comment in
                            Text("— \(comment.text)").font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                }

                Group {
                    if let inspectorMessage {
                        Text(inspectorMessage)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.positive)
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                    if let inspectorError {
                        Text(inspectorError)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.accent)
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                }
                .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: inspectorMessage)
                .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: inspectorError)

                if !video.hashtags.isEmpty {
                    SwissHairline()
                    Text(video.hashtags.map { "#\($0)" }.joined(separator: " "))
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
                }

                SwissHairline()

                VStack(alignment: .leading, spacing: 8) {
                    if !video.downloaded {
                        Button("Download to Ads", action: download)
                            .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                            .disabled(busy)
                    }
                    if video.downloaded, let file = video.moviePath {
                        Button("Show Movie in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    }
                    if let url = AnalyticsCore.postURL(for: video) {
                        Link("Open on \(video.platformLabel) ↗", destination: url)
                            .font(SwissFont.microStrong)
                            .foregroundStyle(SwissColor.ink)
                    }
                    Button("Link Local Movie", action: attach)
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    HStack(spacing: 6) {
                        Button(video.isLikelyAd ? "Mark Organic" : "Mark as Ad") {
                            let target: AdOverrideState = video.isLikelyAd ? .organic : .ad
                            localBusy = true
                            Task {
                                defer { localBusy = false }
                                do {
                                    try await onSetAdOverride(target)
                                    inspectorMessage = target == .ad ? "Marked as ad." : "Marked as organic."
                                } catch {
                                    inspectorError = error.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        .disabled(localBusy || busy)
                        if video.adOverride != nil {
                            Button("Auto") {
                                localBusy = true
                                Task {
                                    defer { localBusy = false }
                                    do {
                                        try await onSetAdOverride(.auto)
                                        inspectorMessage = "Reset to automatic detection."
                                    } catch {
                                        inspectorError = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                            .disabled(localBusy || busy)
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(SwissColor.surface)
        .onAppear { syncDrafts() }
        .onChange(of: AdTagDraft(video: video)) { _, saved in
            guard let original = baseline, original.post == saved.post else { syncDrafts(); return }
            let draft = editedTags.rebased(from: original, onto: saved, pending: &pendingTags)
            baseline = saved
            display(draft)
        }
        .onChange(of: video.id) { _, _ in
            syncDrafts()
            vocInsights = nil
            inspectorMessage = nil
            inspectorError = nil
        }
    }

    private func adRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(SwissFont.micro)
                .foregroundStyle(SwissColor.inkSecondary)
            Spacer()
            Text(value)
                .font(SwissFont.microTabular)
                .foregroundStyle(SwissColor.ink)
                .lineLimit(1)
        }
    }

    private var editedTags: AdTagDraft {
        var tags = AdTagDraft(video: video)
        tags.brand = brandDraft
        tags.format = formatDraft
        tags.hook = hookDraft
        tags.cta = ctaDraft
        return tags
    }

    private func syncDrafts() {
        pendingTags.removeAll()
        let saved = AdTagDraft(video: video)
        baseline = saved
        display(saved)
    }

    private func display(_ draft: AdTagDraft) {
        brandDraft = draft.brand
        formatDraft = draft.format
        hookDraft = draft.hook
        ctaDraft = draft.cta
    }

    private var tagChanges: [AdTagDraft.Field: String] {
        baseline.map { editedTags.pendingFields(from: $0) } ?? [:]
    }

    private func saveTags() {
        let changes = tagChanges
        guard !changes.isEmpty else { return }
        display(editedTags.trimmed)
        pendingTags = changes
        localBusy = true
        inspectorMessage = nil
        inspectorError = nil
        Task {
            defer { localBusy = false }
            do {
                try await onTagVideo(video, changes[\.brand], changes[\.format], changes[\.hook], changes[\.cta], nil)
                inspectorMessage = "Saved tags."
            } catch {
                pendingTags.removeAll()
                inspectorError = error.localizedDescription
            }
        }
    }

    private func runDeconstruction() {
        localBusy = true
        inspectorMessage = nil
        inspectorError = nil
        let input = editedTags
        let brand = tagChanges[\.brand]
        Task {
            defer { localBusy = false }
            do {
                if CreativeDeconstructor.needsLessonPublication(video) {
                    try await onReconcileLesson(video.postKey)
                    inspectorMessage = "Saved the existing analysis to lesson.json."
                    return
                }
                let decon = try await CreativeDeconstructor.deconstruct(video: video)
                guard input == editedTags else { return }
                try await onTagVideo(
                    video,
                    brand,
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
        let baseURL = FirecrawlKeyStore.loadLocalURL()
        Task {
            defer { localBusy = false }
            do {
                var texts = video.usableComments.map(\.text)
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
