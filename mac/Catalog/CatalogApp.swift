import SwiftUI
import UniformTypeIdentifiers

@main
struct CatalogApp: App {
    var body: some Scene {
        Window("SM Analysis", id: "catalog") { CatalogView() }
            .defaultSize(width: 1130, height: 740)
            .windowResizability(.contentMinSize)
    }
}

struct CatalogView: View {
    private enum ActiveSheet: Identifiable {
        case importPlaylist
        case trackCreator
        case linkAccount(Creator)
        case draftDM(Creator)
        case observation(Video?)
        case commandPalette
        case batchRefresh

        var id: String {
            switch self {
            case .importPlaylist: "importPlaylist"
            case .trackCreator: "trackCreator"
            case .linkAccount(let creator): "linkAccount-\(creator.id)"
            case .draftDM(let creator): "draftDM-\(creator.id)"
            case .observation(let video): "observation-\(video?.postKey.description ?? "new")"
            case .commandPalette: "commandPalette"
            case .batchRefresh: "batchRefresh"
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = CatalogStore()
    @State private var route: WorkspaceRoute = .allVideos
    @State private var filter = GalleryFilter()
    @State private var selected: PostKey?
    @State private var activeSheet: ActiveSheet?
    @State private var pendingSheet: ActiveSheet?
    @State private var handle = ""
    @State private var playlistLink = ""
    @State private var chosen = Set<PostKey>()

    @State private var nicheQuery = ""
    @State private var nichePlatform: Platform = .tiktok
    @State private var adPlatform: Platform = .tiktok
    @State private var adTopic: String?
    @State private var linkHandle = ""
    @State private var linkPlatform: Platform = .youtube
    @State private var outreachNotesDraft = ""
    @State private var risingReads = RisingFeedReadState()
    @State private var risingScope: SessionDataScope?
    @State private var videoCreatorSeed: VideoCreatorSeed? = nil

    private var library: Library { store.library }
    private var loadState: CatalogLoadState { store.loadState }
    private var localFirecrawlOnline: Bool? { store.localFirecrawlOnline }
    private var savedNiches: Set<String> { store.savedNiches }
    private var archivedTopics: Set<String> { store.archivedTopics }

    private var playlist: CatalogPlaylist? { library.playlists.first { $0.id == filter.playlistID } }
    private var visible: [Video] { filter.apply(to: library) }
    private var creator: Creator? { library.creators.first { $0.id == filter.creatorID } }
    private var searchTerms: [String] { filter.searchTerms(in: library) }

    private var keptNiches: [String] { store.keptNiches }
    private var researchSearchTerms: [String] { store.researchSearchTerms }
    private var archivedSearchTerms: [String] { store.archivedSearchTerms }

    private var tags: [String] {
        let base = filter.searchTerm.map { term in
            filter.scope(library).filter { $0.hasSearchTerm(term) }
        } ?? filter.scope(library)
        return Set(base.flatMap(\.hashtags)).sorted()
    }

    private func workspace(now: Date) -> some View {
        let scope = risingScope ?? .anonymous
        let feed = RisingFeedSnapshot(library: library, scope: scope, lastSeenAt: risingReads.lastSeenAt(in: scope), now: now)
        return NavigationSplitView {
            List(selection: Binding(get: { route }, set: { navigate(to: $0 ?? .allVideos) })) {
                Section {
                    Label("All Videos", systemImage: "square.grid.2x2").tag(WorkspaceRoute.allVideos)
                    HStack {
                        Label("Rising Feed", systemImage: "chart.line.uptrend.xyaxis")
                        Spacer()
                        let unread = feed.unreadCount
                        if unread > 0 {
                            Text("\(unread)")
                                .font(SwissFont.kicker.monospacedDigit())
                                .foregroundStyle(.white)
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(SwissColor.accent, in: Rectangle())
                                .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                                .accessibilityLabel("\(unread) unread videos in \(scope.displayName)")
                        }
                    }
                    .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: feed.unreadCount)
                    .tag(WorkspaceRoute.risingFeed)
                    Label("Niche Explorer", systemImage: "magnifyingglass").tag(WorkspaceRoute.nicheExplorer)
                    Label("Ad Explorer", systemImage: "megaphone").tag(WorkspaceRoute.adExplorer)
                    Label("Creator Pipeline", systemImage: "person.2").tag(WorkspaceRoute.creatorPipeline)
                    Label("Hook & Opportunity Bank", systemImage: "text.quote").tag(WorkspaceRoute.hookBank)
                    Label("Video Creator", systemImage: "film.stack").tag(WorkspaceRoute.videoCreator)
                } header: {
                    SwissKicker("Workspace")
                }
                if !keptNiches.isEmpty || !researchSearchTerms.isEmpty {
                    Section {
                        Label("Compare Niches", systemImage: "tablecells").tag(WorkspaceRoute.scorecard)
                        ForEach(keptNiches, id: \.self) { term in
                            Label(term, systemImage: "star.fill").tag(WorkspaceRoute.topic(term))
                        }
                    } header: {
                        SwissKicker("Niches")
                    }
                }
                if !researchSearchTerms.isEmpty {
                    Section {
                        ForEach(researchSearchTerms, id: \.self) { term in
                            Label(term, systemImage: "number").tag(WorkspaceRoute.topic(term))
                        }
                    } header: {
                        SwissKicker("Search Terms")
                    }
                }
                if !library.playlists.isEmpty {
                    Section {
                        ForEach(library.playlists) { list in
                            Label(list.name, systemImage: "list.bullet").tag(WorkspaceRoute.playlist(list.id))
                        }
                    } header: {
                        SwissKicker("Playlists")
                    }
                }
                Section {
                    ForEach(library.creators.filter(\.isTracked)) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Rectangle()
                                    .fill(item.trackingSummary != nil ? SwissColor.positive : SwissColor.inkTertiary)
                                    .frame(width: 5, height: 5)
                                Text(item.displayName)
                                    .font(SwissFont.bodyStrong)
                                    .lineLimit(1)
                                Spacer()
                                if let summary = item.trackingSummary {
                                    Text(summary)
                                        .font(SwissFont.kicker)
                                        .foregroundStyle(SwissColor.inkSecondary)
                                }
                            }
                            Text("\(item.platformSummary) · \(item.lastCheck == nil ? "Unchecked" : checkDate(item.lastCheck))")
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                                .padding(.leading, 11)
                        }
                        .padding(.vertical, 2)
                        .tag(WorkspaceRoute.creator(item.id))
                    }
                } header: {
                    SwissKicker("Tracked Creators")
                }
                Section {
                    HStack {
                        Label("Archive", systemImage: "archivebox")
                        Spacer()
                        if !archivedSearchTerms.isEmpty {
                            Text("\(archivedSearchTerms.count)")
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.inkTertiary)
                        }
                    }
                    .tag(WorkspaceRoute.archive)
                    Label("How It Works", systemImage: "book").tag(WorkspaceRoute.help)
                    Label("Analytics & Scoring", systemImage: "chart.bar").tag(WorkspaceRoute.analyticsHelp)
                } header: {
                    SwissKicker("System")
                }
            }
            .navigationTitle("SM Analysis")
            .navigationSplitViewColumnWidth(min: 170, ideal: 215, max: 320)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    SwissHairline()
                    HStack(spacing: 8) {
                        Button {
                            handle = ""
                            activeSheet = .trackCreator
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("TRACK")
                                    .font(SwissFont.kicker)
                                    .tracking(1.0)
                            }
                            .foregroundStyle(SwissColor.ink)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SwissLinkButtonStyle())

                        Spacer()

                        Button {
                            checkFirecrawlHealth()
                        } label: {
                            HStack(spacing: 5) {
                                Rectangle()
                                    .fill(localFirecrawlOnline == true ? SwissColor.positive : (localFirecrawlOnline == false ? SwissColor.accent : SwissColor.inkTertiary))
                                    .frame(width: 6, height: 6)
                                Text(localFirecrawlOnline == true ? "LOCAL ON" : (localFirecrawlOnline == false ? "LOCAL OFF" : "LOCAL…"))
                                    .font(SwissFont.kicker)
                                    .foregroundStyle(SwissColor.inkSecondary)
                            }
                            .animation(SwissMotion.state, value: localFirecrawlOnline)
                        }
                        .buttonStyle(SwissLinkButtonStyle())
                        .help("Firecrawl Local status (\(FirecrawlKeyStore.loadLocalURL())). Click to re-check.")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        } detail: {
            detailContent(feed: feed)
        }
    }

    var body: some View {
        let availableScopes = SessionDataScope.availableScopes(in: library.videos, includeAllAccountsOption: true).map(\.scope)
        TimelineView(.everyMinute) { _ in
            workspace(now: Date())
        }
        .frame(minWidth: 680, maxWidth: .infinity, minHeight: 460, maxHeight: .infinity)
        .toolbar {
            Button("Jump (⌘K)", systemImage: "command") { activeSheet = .commandPalette }
                .keyboardShortcut("k", modifiers: .command)
                .help("Open Command Palette (⌘K)")
            Button("Refresh All", systemImage: "arrow.trianglehead.2.clockwise.rotate.90") { activeSheet = .batchRefresh }
                .labelStyle(.titleAndIcon)
                .help("Batch refresh saved niches and tracked creators")
            Menu {
                Button("Import TikTok Playlist…", systemImage: "link.badge.plus") { activeSheet = .importPlaylist }
                    .keyboardShortcut("i")
                Button("Record Video Observation…", systemImage: "plus.rectangle") { activeSheet = .observation(nil) }
                Button("Import Check JSON…", systemImage: "square.and.arrow.down") {
                    chooseFile(types: [.json]) { run(["record-check", $0.path]) }
                }
                if let primary = creator?.primaryAccount {
                    Divider()
                    Button("Mark @\(primary.handle) Checked", systemImage: "checkmark.circle") {
                        run(["mark-checked", primary.handle.rawValue, "--platform", primary.platform.rawValue])
                    }
                }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .help("Import playlist, record video, or import check")
            Button("Reload", systemImage: "arrow.clockwise") { run() }
                .keyboardShortcut("r")
        }
        .disabled(loadState.isBusy)
        .onChange(of: availableScopes, initial: true) { _, available in
            guard !library.videos.isEmpty, risingScope.map(available.contains) != true else { return }
            let preferred = SessionDataScope.preferredScope(videos: library.videos, allowAllAccounts: true)
            risingScope = available.contains(preferred) ? preferred :
                SessionDataScope.preferredScope(assignedAccountNames: [], videos: library.videos, allowAllAccounts: true)
        }
        .task {
            if !loadState.isLoaded { run() }
            checkFirecrawlHealth()
        }
        .onChange(of: visible.map(\.id)) { _, ids in
            chosen.formIntersection(ids)
            if let selected, !ids.contains(selected) { self.selected = nil }
        }
        .sheet(item: $activeSheet, onDismiss: {
            if let next = pendingSheet {
                pendingSheet = nil
                activeSheet = next
            }
        }) { sheet in
            sheetContent(for: sheet)
        }
        .alert("Catalog error", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") {}
        } message: { Text(store.error ?? "") }
    }

    @ViewBuilder
    private func sheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .importPlaylist:
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("TIKTOK PLAYLIST")
                    Text("Import TikTok playlist")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                }
                SwissTextField(
                    placeholder: "Paste a TikTok creator playlist URL",
                    text: $playlistLink,
                    onSubmit: {
                        if !playlistLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            importPlaylist()
                        }
                    }
                )
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { activeSheet = nil }
                        .buttonStyle(SwissOutlineButtonStyle())
                    Button("Import playlist") { importPlaylist() }
                        .buttonStyle(SwissPrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                        .disabled(playlistLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(22)
            .frame(width: 470)
            .background(SwissColor.surface)

        case .trackCreator:
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("CREATOR")
                    Text("Track creator")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                }
                SwissTextField(
                    placeholder: "Creator handle (e.g. @asl_for_teens)",
                    text: $handle,
                    onSubmit: {
                        if !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            track()
                        }
                    }
                )
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { activeSheet = nil }
                        .buttonStyle(SwissOutlineButtonStyle())
                    Button("Track creator") { track() }
                        .buttonStyle(SwissPrimaryButtonStyle())
                        .disabled(handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 360)
            .background(SwissColor.surface)

        case .linkAccount(let targetCreator):
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("CROSS-PLATFORM")
                    Text("Link Account to \(targetCreator.displayName)")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                }
                Picker("Platform", selection: $linkPlatform) {
                    ForEach(Platform.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                SwissTextField(placeholder: "Handle (e.g. @asl_for_teens)", text: $linkHandle)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { activeSheet = nil }
                        .buttonStyle(SwissOutlineButtonStyle())
                    Button("Link account") {
                        activeSheet = nil
                        run(["link-account", targetCreator.id, linkHandle, "--platform", linkPlatform.rawValue])
                    }
                    .buttonStyle(SwissPrimaryButtonStyle())
                    .disabled(linkHandle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(22)
            .frame(width: 400)
            .background(SwissColor.surface)

        case .draftDM(let targetCreator):
            CreatorOutreachSheet(creator: targetCreator, library: library) { subject in
                let note = (targetCreator.outreachNotes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? targetCreator.outreachNotes!
                    : "DM drafted: \(subject)"
                run(["set-outreach", targetCreator.id, "--status", CreatorOutreachStatus.contacted.rawValue, "--notes", note])
            }

        case .observation(let video):
            let preferredPlatform: Platform? = switch filter.formatFilter {
            case .all: filter.platform
            case .tiktok: .tiktok
            case .ytShorts, .ytLong: .youtube
            }
            let account = if let preferredPlatform {
                creator?.accounts.first { $0.platform == preferredPlatform }
            } else {
                creator?.primaryAccount
            }
            ObservationForm(
                creatorHandle: account?.handle.rawValue ?? "",
                video: video, initialPlatform: account?.platform ?? preferredPlatform ?? .tiktok, accounts: creator?.accounts ?? []
            ) { data in
                try await record(data)
            }

        case .commandPalette:
            let index = CommandPaletteIndex(
                allTerms: keptNiches + researchSearchTerms,
                savedNiches: savedNiches,
                creators: library.creators
            ) { term in AnalyticsCore.videos(in: library, matchingTerm: term).count }
            CommandPaletteSheet(index: index) { action in
                switch action {
                case .route(let target, _, _):
                    navigate(to: target)
                case .topic(let term, _, _):
                    navigate(to: .topic(term))
                case .creator(let id, _, _, _):
                    navigate(to: .creator(id))
                case .scrapeQuery(let term):
                    navigate(to: .nicheExplorer)
                    nicheQuery = term
                case .batchRefresh:
                    pendingSheet = .batchRefresh
                }
            }

        case .batchRefresh:
            BatchRefreshSheet(
                keptNiches: keptNiches,
                allActiveTerms: keptNiches + researchSearchTerms,
                trackedCreators: library.creators.filter(\.isTracked),
                librarySnapshot: library,
                onImportPosts: { posts, topic, source, session in
                    try await importNichePosts(posts, topic: topic, source: source, session: session)
                },
                onSyncWindow: { posts, topic, window, source, session in
                    try await store.syncWindowPosts(posts, topic: topic, window: window, source: source, session: session)
                },
                onFetchFollowers: { platform, handles in
                    try await fetchAndSaveFollowers(platform: platform, handles: handles)
                },
                latestLibrary: { library }
            )
        }
    }

    @ViewBuilder private func detailContent(feed: RisingFeedSnapshot) -> some View {
        switch route {
        case .help:
            HelpView(mediaFolder: library.mediaFolder)
        case .analyticsHelp:
            AnalyticsHelpView()
        case .risingFeed:
            RisingFeedView(
                library: library,
                feed: feed,
                dataScope: Binding(get: { feed.scope }, set: { risingScope = $0 }),
                onMarkAllSeen: {
                    risingReads.markAllSeen(in: feed.scope, through: feed.evaluatedAt)
                },
                onOpenVideo: { video in
                    navigate(to: .allVideos)
                    filter = GalleryFilter(searchTerm: video.topic)
                    selected = video.id
                },
                onOpenTopic: { navigate(to: .topic($0)) },
                onBatchRefresh: { activeSheet = .batchRefresh }
            )
        case .creatorPipeline:
            CreatorPipelineView(
                library: library,
                onOpenCreator: { navigate(to: .creator($0)) },
                onUpdateOutreach: { creatorID, status, notes in
                    var args = ["set-outreach", creatorID, "--status", status.rawValue]
                    if let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                        args += ["--notes", trimmed]
                    }
                    run(args)
                },
                onSetTracking: { handle, platform, content, ads in
                    try await setTrackingAsync(handle: handle, platform: platform, content: content, ads: ads)
                }
            )
        case .hookBank:
            HookBankView(
                library: library,
                onOpenVideo: { video in
                    if video.isLikelyAd {
                        adPlatform = video.platform
                        adTopic = video.topic
                        navigate(to: .adExplorer)
                    } else {
                        navigate(to: .allVideos)
                        filter = GalleryFilter(searchTerm: video.topic)
                        selected = video.id
                    }
                },
                onSendToVideoCreator: { seed in
                    videoCreatorSeed = seed
                    navigate(to: .videoCreator)
                }
            )
        case .videoCreator:
            VideoCreatorView(
                library: library,
                incomingSeed: $videoCreatorSeed
            )
        case .scorecard:
            NicheScorecardView(
                allTerms: keptNiches + researchSearchTerms,
                savedNiches: savedNiches,
                library: library,
                onOpenDashboard: { navigate(to: .topic($0)) },
                onToggleSavedNiche: { toggleSavedNiche($0) },
                onBatchRefresh: { activeSheet = .batchRefresh }
            )
        case .archive:
            ArchivedDashboardsView(
                archivedTerms: archivedSearchTerms,
                library: library,
                onOpen: { navigate(to: .topic($0)) },
                onRestore: { restoreTopic($0) },
                onDelete: { deleteTopic($0) }
            )
        case .topic(let term):
            let normalized = AnalyticsCore.normalizedTerm(term)
            SearchTermDashboardView(
                term: term,
                isSavedNiche: savedNiches.contains(normalized),
                isArchived: archivedTopics.contains(normalized),
                library: library,
                onToggleSavedNiche: { toggleSavedNiche(term) },
                onArchive: { archiveTopic(term) },
                onRestore: { restoreTopic(term) },
                onDelete: { deleteTopic(term) },
                onOpenNicheExplorer: { queryTerm, platform in
                    nichePlatform = platform
                    nicheQuery = queryTerm
                    route = .nicheExplorer
                    selected = nil
                },
                onOpenAdExplorer: { queryTerm, platform in
                    adPlatform = platform
                    adTopic = queryTerm
                    route = .adExplorer
                    selected = nil
                },
                onSetTracking: { handle, platform, content, ads in
                    try await setTrackingAsync(handle: handle, platform: platform, content: content, ads: ads)
                },
                onResolveYouTubeCreators: { videos, topic in
                    try await resolveYouTubeCreators(videos, topic: topic)
                },
                onFetchFollowers: { platform, handles in
                    try await fetchAndSaveFollowers(platform: platform, handles: handles)
                },
                batchDeconstruction: { scope in store.batchDeconstruction(in: scope, download: downloadCatalogVideo) },
                onDownloadVideo: { video in
                    try await downloadCatalogVideo(video)
                },
                onTagVideo: { video, brand, format, hook, cta, deconstruction in
                    try await tagVideo(video, brand: brand, format: format, hook: hook, cta: cta, deconstruction: deconstruction)
                },
                onReconcileLesson: { key in try await store.reconcileLesson(for: key) },
                onSaveComments: { video, comments in
                    try await saveVideoComments(video, comments: comments)
                },
                onAddOpportunityKeyword: { term, category, phrase in
                    try await store.addOpportunityKeyword(term: term, category: category, phrase: phrase)
                },
                onRemoveOpportunityKeyword: { term, category, phrase in
                    try await store.removeOpportunityKeyword(term: term, category: category, phrase: phrase)
                },
                onSyncStats: { videos, topic in
                    try await store.enrichVideoStats(videos: videos, topic: topic)
                },
                onToggleFavorite: { video, favorite in
                    try await store.setFavorite(video, favorite: favorite)
                }
            )
        case .nicheExplorer:
            NicheExplorerView(
                library: library,
                query: $nicheQuery,
                platformFilter: $nichePlatform,
                onImport: { posts, topic, source, session in
                    try await importNichePosts(posts, topic: topic, source: source, session: session)
                },
                onSyncWindow: { posts, topic, window, source, session in
                    try await store.syncWindowPosts(posts, topic: topic, window: window, source: source, session: session)
                },
                onToggleFavorite: { video, favorite in
                    try await store.setFavorite(video, favorite: favorite)
                },
                onSaveNiche: { query, platform, session, suggestions, users in
                    try await saveNicheMetadata(query: query, platform: platform, session: session, suggestions: suggestions, users: users)
                },
                onSetTracking: { handle, platform, content, ads in
                    try await setTrackingAsync(handle: handle, platform: platform, content: content, ads: ads)
                },
                onSyncStats: { videos, topic in
                    try await store.enrichVideoStats(videos: videos, topic: topic)
                }
            )
        case .adExplorer:
            AdExplorerView(
                library: library,
                platformFilter: $adPlatform,
                selectedTopic: $adTopic,
                onDownloadAd: { url, topic, cookiePath, handle in
                    try await downloadAd(url: url, topic: topic, cookieFile: cookiePath, handle: handle)
                },
                onAttachMovie: { key, movieURL in
                    run(["attach-movie", key.postId, movieURL.path, "--platform", key.platform.rawValue])
                },
                onTagVideo: { video, brand, format, hook, cta, deconstruction in
                    try await tagVideo(video, brand: brand, format: format, hook: hook, cta: cta, deconstruction: deconstruction)
                },
                onReconcileLesson: { try await store.reconcileLesson(for: $0) },
                onSaveComments: { video, comments in
                    try await saveVideoComments(video, comments: comments)
                },
                onSetTracking: { handle, platform, content, ads in
                    try await setTrackingAsync(handle: handle, platform: platform, content: content, ads: ads)
                },
                onSetAdOverride: { video, state in
                    try await setAdOverrideAsync(video, state: state)
                }
            )
        case .allVideos, .playlist, .creator:
            galleryDetailView
        }
    }

    @ViewBuilder private var galleryDetailView: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        SwissKicker(playlist != nil ? "Playlist" : (creator != nil ? "Tracked Creator" : "Video Library"))
                        Text(playlist?.name ?? creator?.displayName ?? filter.searchTerm ?? "All Videos")
                            .font(SwissFont.displayTitle)
                            .tracking(-0.5)
                            .foregroundStyle(SwissColor.ink)
                    }
                    Spacer()
                    Text("\(visible.count) VIDEO\(visible.count == 1 ? "" : "S")")
                        .font(SwissFont.kicker.monospacedDigit())
                        .foregroundStyle(SwissColor.inkSecondary)
                        .padding(.bottom, 4)
                }

                SwissFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    SwissSearchField(
                        placeholder: "Search title, @handle, #tag, brand…",
                        text: $filter.searchText,
                        width: 225
                    )

                    ForEach(ScorecardFormatFilter.allCases) { format in
                        Button(format.rawValue) { filter.formatFilter = format }
                            .buttonStyle(SwissOutlineButtonStyle(active: filter.formatFilter == format, compact: true))
                    }

                    if !searchTerms.isEmpty {
                        Picker("Search term", selection: $filter.searchTerm) {
                            Text("All search terms").tag(String?.none)
                            ForEach(searchTerms, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 175)
                    }
                    Picker("Hashtag", selection: $filter.hashtag) {
                        Text("All hashtags").tag(String?.none)
                        ForEach(tags, id: \.self) { Text("#\($0)").tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 165)
                    Picker("Status", selection: $filter.downloads) {
                        ForEach(DownloadFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 145)

                    Button("Outlier topics") {
                        filter.outliersOnly.toggle()
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: filter.outliersOnly, compact: true))
                }

                if let creator {
                    CreatorCRMHeader(
                        creator: creator,
                        videos: library.videos.filter { $0.creatorId == creator.id },
                        notesDraft: $outreachNotesDraft,
                        onUpdateOutreach: { status, notes in
                            var args = ["set-outreach", creator.id, "--status", status.rawValue]
                            let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                            args += ["--notes", trimmed]
                            run(args)
                        },
                        onLinkPlatform: {
                            linkHandle = ""
                            linkPlatform = creator.accounts.contains { $0.platform == .tiktok } ? .youtube : .tiktok
                            activeSheet = .linkAccount(creator)
                        },
                        onSetTracking: { content, ads in
                            if let primary = creator.primaryAccount {
                                run([
                                    "set-tracking", primary.handle.rawValue,
                                    "--platform", primary.platform.rawValue,
                                    "--content", content ? "true" : "false",
                                    "--ads", ads ? "true" : "false",
                                ])
                            }
                        },
                        onDraftDM: {
                            activeSheet = .draftDM(creator)
                        }
                    )
                    .onAppear { outreachNotesDraft = creator.outreachNotes ?? "" }
                    .onChange(of: creator.id) { _, _ in outreachNotesDraft = creator.outreachNotes ?? "" }
                }

                if let playlist {
                    let available = playlist.entries.filter(\.saveAvailable).count
                    HStack {
                        Text("\(playlist.entries.count) videos · \(available) available to download")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                        Spacer()
                        Button(chosen.isEmpty ? "Download selected" : "Download (\(chosen.count))") {
                            downloadSelection(playlist)
                        }
                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                        .disabled(chosen.isEmpty)
                    }
                }

                if let activity = loadState.activityLabel {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text(activity).font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
            .background(SwissColor.surface)

            SwissHairline()
            gallery
        }
        .background(SwissColor.canvas)
        .navigationTitle(playlist?.name ?? creator?.displayName ?? filter.searchTerm ?? "All Videos")
        .inspector(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let video = visible.first(where: { $0.id == selected }) {
                Inspector(video: video,
                          evidence: library.outliers.filter { $0.platform == video.platform && $0.posts.contains(video.postId) },
                          selectTag: { filter.hashtag = $0 },
                          record: { activeSheet = .observation(video) },
                          attach: { chooseFile(types: [.movie], startingIn: library.mediaFolder) { run(["attach-movie", video.postId, $0.path, "--platform", video.platform.rawValue]) } },
                          toggleAd: { state in
                              Task {
                                  do {
                                      try await store.setAdOverride(video, state: state)
                                  } catch {
                                      store.error = error.localizedDescription
                                  }
                              }
                          },
                          onDownloadVideo: { v in
                              try await downloadCatalogVideo(v)
                          },
                          onTagVideo: { v, brand, format, hook, cta, decon in
                              try await tagVideo(v, brand: brand, format: format, hook: hook, cta: cta, deconstruction: decon)
                          },
                          onReconcileLesson: { try await store.reconcileLesson(for: $0) },
                          onSaveComments: { v, comments in
                              try await saveVideoComments(v, comments: comments)
                          },
                          onToggleFavorite: { v, favorite in
                              try await store.setFavorite(v, favorite: favorite)
                          })
                    .inspectorColumnWidth(min: 270, ideal: 315, max: 380)
            }
        }
    }

    @ViewBuilder private var gallery: some View {
        if loadState.isInitialLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visible.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SwissKicker(library.videos.isEmpty ? "EMPTY LIBRARY" : "NO MATCHES")
                Text(library.videos.isEmpty ? "No videos in catalog yet" : "No matching videos")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SwissColor.ink)
                Text(library.videos.isEmpty
                    ? "Import a TikTok playlist, scrape a keyword in Niche Explorer, or record an observation."
                    : (filter.outliersOnly ? "Outliers require five comparable posts on the same platform." : "Adjust creator, search term, hashtag, or download status filters."))
                    .font(SwissFont.body)
                    .foregroundStyle(SwissColor.inkSecondary)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            let availability = Dictionary((playlist?.entries ?? []).map { ($0.postId, $0.saveAvailable) }, uniquingKeysWith: { _, latest in latest })
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 205, maximum: 290), spacing: 18)], spacing: 18) {
                    ForEach(visible) { video in
                        VideoCard(video: video, selected: selected == video.id, saveAvailable: availability[video.postId]) { selected = video.id }
                            .overlay(alignment: .topLeading) {
                                if availability[video.postId] == true && !video.downloaded {
                                    Toggle(isOn: Binding(get: { chosen.contains(video.id) }, set: { enabled in
                                        if enabled { chosen.insert(video.id) } else { chosen.remove(video.id) }
                                    })) { Text("Select \(video.name) for download") }
                                    .toggleStyle(.checkbox).labelsHidden().padding(6)
                                    .background(SwissColor.surface.opacity(0.92), in: Rectangle())
                                    .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                                    .padding(8)
                                }
                            }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
            }
        }
    }

    private func navigate(to target: WorkspaceRoute) {
        route = target
        selected = nil
        chosen.removeAll()
        switch target {
        case .nicheExplorer:
            nicheQuery = ""
        case .adExplorer:
            adTopic = nil
        case .playlist(let id):
            filter.playlistID = id
            filter.creatorID = nil
            filter.searchTerm = nil
        case .creator(let id):
            filter.playlistID = nil
            filter.creatorID = id
            filter.searchTerm = nil
        case .allVideos:
            filter.playlistID = nil
            filter.creatorID = nil
            filter.searchTerm = nil
        default:
            break
        }
        if let tag = filter.hashtag, !tags.contains(tag) { filter.hashtag = nil }
    }

    private func updateTopicState(_ term: String, to state: TopicWorkspaceState, thenRoute: WorkspaceRoute? = nil) {
        if let thenRoute { route = thenRoute }
        store.updateTopicState(term, to: state)
    }

    private func toggleSavedNiche(_ term: String) {
        let key = AnalyticsCore.normalizedTerm(term)
        let next: TopicWorkspaceState = savedNiches.contains(key) ? .active : .saved
        updateTopicState(term, to: next)
    }

    private func archiveTopic(_ term: String) {
        let nextRoute: WorkspaceRoute? = {
            if case .topic(let current) = route, current.caseInsensitiveCompare(term) == .orderedSame {
                return .archive
            }
            return nil
        }()
        updateTopicState(term, to: .archived, thenRoute: nextRoute)
    }

    private func restoreTopic(_ term: String) {
        updateTopicState(term, to: .active, thenRoute: .topic(term))
    }

    private func deleteTopic(_ term: String) {
        if case .topic(let current) = route, current.caseInsensitiveCompare(term) == .orderedSame {
            route = .allVideos
        }
        if nicheQuery.caseInsensitiveCompare(term) == .orderedSame { nicheQuery = "" }
        if adTopic.map(AnalyticsCore.normalizedTerm) == AnalyticsCore.normalizedTerm(term) { adTopic = nil }
        store.deleteTopic(term) { pruneStaleFilters() }
    }

    private func downloadAd(url: String, topic: String?, cookieFile: String?, handle: CreatorHandle? = nil) async throws -> String {
        try await store.downloadAd(url: url, topic: topic, cookieFile: cookieFile, handle: handle)
    }

    private func downloadCatalogVideo(_ video: Video) async throws -> String {
        guard let url = video.downloadURL?.absoluteString else {
            throw NSError(domain: "SMAnalysis", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot construct post URL for \(video.postId)."])
        }
        let cookiePath: String?
        if video.platform == .youtube {
            cookiePath = nil
        } else {
            guard let resolved = MediaDownloadAuthHelper.resolveCookiePathIfNeeded(
                for: url,
                term: video.topic,
                creatorID: video.creatorId
            ) else {
                throw CancellationError()
            }
            cookiePath = resolved
        }
        return try await store.downloadVideo(
            url: url,
            topic: video.topic,
            handle: video.handle,
            cookieFile: cookiePath,
            bucket: video.isLikelyAd ? .ad : .content
        )
    }

    private func importNichePosts(_ posts: [NichePost], topic: String, source: String, session: SessionContext) async throws -> Int {
        try await store.importNichePosts(posts, topic: topic, source: source, session: session)
    }

    private func resolveYouTubeCreators(_ videos: [Video], topic: String) async throws -> Int {
        try await store.resolveYouTubeCreators(videos, topic: topic)
    }

    private func fetchAndSaveFollowers(platform: Platform, handles: [CreatorHandle]) async throws -> Int {
        try await store.fetchAndSaveFollowers(platform: platform, handles: handles)
    }

    private func setAdOverrideAsync(_ video: Video, state: AdOverrideState) async throws {
        try await store.setAdOverride(video, state: state)
    }

    private func saveNicheMetadata(query: String, platform: Platform, session: SessionContext, suggestions: [String]?, users: [ScrapedNicheUser]?) async throws {
        try await store.saveNicheMetadata(query: query, platform: platform, session: session, suggestions: suggestions, users: users)
    }

    private func setTrackingAsync(handle: CreatorHandle, platform: Platform, content: Bool, ads: Bool) async throws {
        try await store.setTracking(handle: handle, platform: platform, content: content, ads: ads)
    }

    private func tagVideo(
        _ video: Video,
        brand: String?,
        format: String?,
        hook: String?,
        cta: String?,
        deconstruction: CreativeDeconstruction?
    ) async throws {
        try await store.tagVideo(video, brand: brand, format: format, hook: hook, cta: cta, deconstruction: deconstruction)
    }

    private func saveVideoComments(_ video: Video, comments: [ScrapedCommentItem]) async throws -> Int {
        try await store.saveVideoComments(video, comments: comments)
    }

    private func importPlaylist() {
        guard !loadState.isBusy else { return }
        activeSheet = nil
        store.importPlaylist(link: playlistLink) { id in
            pruneStaleFilters()
            navigate(to: .playlist(id))
        }
    }

    private func downloadSelection(_ playlist: CatalogPlaylist) {
        let posts = visible.filter { chosen.contains($0.id) }
        store.downloadSelection(playlistID: playlist.id, posts: posts) { key in
            chosen.remove(key)
        }
    }

    private func track() {
        guard !handle.isEmpty else { return }
        activeSheet = nil
        run(["track", handle])
    }

    private func chooseFile(types: [UTType], startingIn: String? = nil, then: (URL) -> Void) {
        let panel = NSOpenPanel()
        if let startingIn { panel.directoryURL = URL(fileURLWithPath: startingIn, isDirectory: true) }
        panel.allowedContentTypes = types
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { then(url) }
    }

    private func pruneStaleFilters() {
        if let term = filter.searchTerm, !searchTerms.contains(where: { AnalyticsCore.normalizedTerm($0) == AnalyticsCore.normalizedTerm(term) }) {
            filter.searchTerm = nil
        }
        if let tag = filter.hashtag, !tags.contains(tag) { filter.hashtag = nil }
    }

    private func record(_ data: Data) async throws {
        try await store.recordRawCheck(data)
        pruneStaleFilters()
    }

    private func checkFirecrawlHealth() {
        store.checkFirecrawlHealth()
    }

    private func run(_ command: [String] = []) {
        store.run(command) {
            pruneStaleFilters()
        }
    }
}

private struct Inspector: View {
    let video: Video
    let evidence: [Outlier]
    let selectTag: (String) -> Void
    let record: () -> Void
    let attach: () -> Void
    let toggleAd: (AdOverrideState) -> Void
    let onDownloadVideo: (Video) async throws -> String
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onReconcileLesson: @MainActor (PostKey) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int
    var onToggleFavorite: ((Video, Bool) async throws -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        SwissKicker(video.platformLabel)
                        Text(video.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(SwissColor.ink)
                        Text("@\(video.handle)")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                    Spacer()
                    if let onToggleFavorite {
                        Button {
                            let nextFav = !video.favorite
                            Task { try? await onToggleFavorite(video, nextFav) }
                        } label: {
                            Image(systemName: video.favorite ? "star.fill" : "star")
                                .font(.system(size: 13))
                                .foregroundStyle(video.favorite ? SwissColor.accent : SwissColor.inkTertiary)
                        }
                        .buttonStyle(SwissIconButtonStyle())
                        .help(video.favorite ? "Remove from Favorites" : "Favorite to preserve permanently")
                    }
                }

                SwissHairline(strong: true)

                if video.downloaded, let path = video.moviePath {
                    InlineVideoPreview(moviePath: path)
                }

                VStack(alignment: .leading, spacing: 7) {
                    if let topic = video.topic { row("Topic", topic) }
                    if let brand = video.brand { row("Brand", brand) }
                    if let format = video.creativeFormat { row("Format", format) }
                    if let hook = video.hookType { row("Hook", hook) }
                    if let velocity = AnalyticsCore.effectiveViewsPerDay(for: video, now: Date()) { row("Velocity", "\(SwissNumber.compact(velocity))/day") }
                    if let days = video.daysActive, days > 0 { row("Tracked", "\(days)d") }
                    row("Session", video.sessionBadgeLabel)
                    row("Observed", checkDate(video.lastObservedAt))
                    if let date = video.publishedAt { row("Posted", checkDate(date)) }
                }

                SwissHairline()

                VStack(alignment: .leading, spacing: 7) {
                    SwissKicker("Metrics")
                    ForEach([("Views", video.views), ("Likes", video.likes), ("Comments", video.comments), ("Shares", video.shares)], id: \.0) { label, count in
                        row(label, count?.formatted() ?? "—")
                    }
                    if let rate = video.metrics.engagementRate {
                        row("Engagement", "\((rate * 100).formatted(.number.precision(.fractionLength(2))))%")
                    }
                    if let weighted = video.metrics.weightedEngagementRate {
                        row("Weighted Eng.", "\((weighted * 100).formatted(.number.precision(.fractionLength(2))))%")
                            .help("(likes + 3×comments + 5×shares) ÷ views × 100%")
                    }
                }

                SwissHairline()

                VideoRankHistoryCard(video: video, term: video.topic, window: video.rankingWindow)

                SwissHairline()

                VideoSnapshotTimelineCard(video: video)

                SwissHairline()

                VideoCreativeToolsSection(
                    video: video,
                    onDownloadVideo: onDownloadVideo,
                    onTagVideo: onTagVideo,
                    onReconcileLesson: onReconcileLesson,
                    onSaveComments: onSaveComments
                )

                if !video.hashtags.isEmpty {
                    SwissHairline()
                    VStack(alignment: .leading, spacing: 6) {
                        SwissKicker("Hashtags")
                        ForEach(video.hashtags, id: \.self) { tag in
                            Button("#\(tag)") { selectTag(tag) }
                                .buttonStyle(.plain)
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                }

                ForEach(evidence) { item in
                    SwissHairline()
                    HStack(alignment: .top, spacing: 8) {
                        Rectangle().fill(SwissColor.accent).frame(width: 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(item.kind == "hashtag" ? "#" : "")\(item.topic) · High \(item.metric)")
                                .font(SwissFont.bodyStrong)
                                .foregroundStyle(SwissColor.ink)
                            Text("Topic median \(item.median.formatted()) (\(item.posts.count) posts) vs. peer median \(item.peerMedian.formatted()) (\(item.peerCount) posts), age \(item.age).")
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                SwissHairline()

                VStack(alignment: .leading, spacing: 8) {
                    if let url = AnalyticsCore.postURL(for: video) {
                        Link("Open on \(video.platformLabel) ↗", destination: url)
                            .font(SwissFont.microStrong)
                            .foregroundStyle(SwissColor.ink)
                    }
                    if video.downloaded, let file = video.moviePath {
                        Button("Show Movie in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    }
                    HStack(spacing: 8) {
                        Button("Link Movie", action: attach)
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        Button("Record Counts", action: record)
                            .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                    }
                    HStack(spacing: 6) {
                        Button(video.isLikelyAd ? "Mark Organic" : "Mark as Ad") {
                            toggleAd(video.isLikelyAd ? .organic : .ad)
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        if video.adOverride != nil {
                            Button("Auto") { toggleAd(.auto) }
                                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(SwissColor.surface)
    }

    private func row(_ label: String, _ value: String) -> some View {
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
}
