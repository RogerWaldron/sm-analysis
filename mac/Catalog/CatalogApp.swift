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
        case observation(Video?)
        case commandPalette
        case batchRefresh

        var id: String {
            switch self {
            case .importPlaylist: "importPlaylist"
            case .trackCreator: "trackCreator"
            case .linkAccount(let creator): "linkAccount-\(creator.id)"
            case .observation(let video): "observation-\(video?.id ?? "new")"
            case .commandPalette: "commandPalette"
            case .batchRefresh: "batchRefresh"
            }
        }
    }

    private enum CatalogLoadState {
        case uninitialized
        case initialLoading
        case ready
        case busy(String?)
        case backgroundRefreshing(String)

        var isLoaded: Bool {
            switch self {
            case .uninitialized, .initialLoading: false
            case .ready, .busy, .backgroundRefreshing: true
            }
        }

        var isInitialLoading: Bool {
            if case .initialLoading = self { true } else { false }
        }

        var isBusy: Bool {
            switch self {
            case .initialLoading, .busy: true
            case .uninitialized, .ready, .backgroundRefreshing: false
            }
        }

        var activityLabel: String? {
            switch self {
            case .busy(let label): label
            case .backgroundRefreshing(let label): label
            case .uninitialized, .initialLoading, .ready: nil
            }
        }
    }

    @State private var library = Library()
    @State private var route: WorkspaceRoute = .allVideos
    @State private var filter = GalleryFilter()
    @State private var selected: String?
    @State private var activeSheet: ActiveSheet?
    @State private var pendingSheet: ActiveSheet?
    @State private var handle = ""
    @State private var playlistLink = ""
    @State private var chosen = Set<String>()
    @State private var loadState: CatalogLoadState = .uninitialized
    @State private var error: String?

    @State private var localFirecrawlOnline: Bool? = nil
    @State private var nicheQuery = ""
    @State private var nichePlatform: NichePlatformFilter = .tiktok
    @State private var adPlatform: NichePlatformFilter = .tiktok
    @State private var adTopic: String?
    @State private var linkHandle = ""
    @State private var linkPlatform: NichePlatformFilter = .youtube
    @State private var outreachNotesDraft = ""

    /// Single source of truth derived directly from SQLite (`library.savedNiches` / `library.archivedTopics`).
    private var savedNiches: Set<String> {
        Set((library.savedNiches ?? []).map(AnalyticsCore.normalizedTerm))
    }

    private var archivedTopics: Set<String> {
        Set((library.archivedTopics ?? []).map(AnalyticsCore.normalizedTerm))
    }

    private var playlist: CatalogPlaylist? { library.playlists.first { $0.id == filter.playlistID } }
    private var visible: [Video] { filter.apply(to: library) }
    private var creator: Creator? { library.creators.first { $0.id == filter.creatorID } }
    private var searchTerms: [String] { filter.searchTerms(in: library) }

    private var allSearchTerms: [String] {
        var seen = Set<String>()
        var terms: [String] = []
        let candidates = GalleryFilter().searchTerms(in: library)
            + library.nicheSuggestions.map(\.query)
            + library.nicheCreators.map(\.query)
        for raw in candidates {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { continue }
            terms.append(clean)
        }
        return terms.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var keptNiches: [String] {
        allSearchTerms.filter {
            let key = AnalyticsCore.normalizedTerm($0)
            return savedNiches.contains(key) && !archivedTopics.contains(key)
        }
    }

    private var researchSearchTerms: [String] {
        allSearchTerms.filter {
            let key = AnalyticsCore.normalizedTerm($0)
            return !savedNiches.contains(key) && !archivedTopics.contains(key)
        }
    }

    private var archivedSearchTerms: [String] {
        allSearchTerms.filter { archivedTopics.contains(AnalyticsCore.normalizedTerm($0)) }
    }

    private var tags: [String] {
        let base = filter.searchTerm.map { term in
            filter.scope(library).filter {
                $0.topic?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(term) == .orderedSame
            }
        } ?? filter.scope(library)
        return Set(base.flatMap(\.hashtags)).sorted()
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { route }, set: { navigate(to: $0 ?? .allVideos) })) {
                Section {
                    Label("All Videos", systemImage: "square.grid.2x2").tag(WorkspaceRoute.allVideos)
                    Label("Niche Explorer", systemImage: "magnifyingglass").tag(WorkspaceRoute.nicheExplorer)
                    Label("Ad Explorer", systemImage: "megaphone").tag(WorkspaceRoute.adExplorer)
                    Label("Creator Pipeline", systemImage: "person.2").tag(WorkspaceRoute.creatorPipeline)
                    Label("Hook & VoC Bank", systemImage: "text.quote").tag(WorkspaceRoute.hookBank)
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
                        .buttonStyle(.plain)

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
                        }
                        .buttonStyle(.plain)
                        .help("Firecrawl Local status (\(FirecrawlKeyStore.loadLocalURL())). Click to re-check.")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        } detail: {
            detailContent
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
                        run(["mark-checked", primary.handle, "--platform", primary.platform])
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
        .alert("Catalog error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder
    private func sheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .importPlaylist:
            VStack(alignment: .leading, spacing: 16) {
                Text("Import TikTok playlist").font(.title2.bold())
                TextField("Playlist link", text: $playlistLink, prompt: Text("Paste a TikTok creator playlist URL"))
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { activeSheet = nil }
                    Button("Import playlist") { importPlaylist() }.keyboardShortcut(.defaultAction)
                        .disabled(playlistLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(22).frame(width: 470)

        case .trackCreator:
            Form {
                TextField("Creator handle", text: $handle).onSubmit { track() }
                HStack {
                    Button("Cancel", role: .cancel) { activeSheet = nil }
                    Button("Track creator") { track() }.disabled(handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }.padding(22).frame(width: 340)

        case .linkAccount(let targetCreator):
            VStack(alignment: .leading, spacing: 14) {
                Text("Link Platform Account to \(targetCreator.displayName)").font(.title3.bold())
                Picker("Platform", selection: $linkPlatform) {
                    ForEach(NichePlatformFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField("Handle (e.g. @asl_for_teens)", text: $linkHandle)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { activeSheet = nil }
                    Button("Link account") {
                        activeSheet = nil
                        run(["link-account", targetCreator.id, linkHandle, "--platform", linkPlatform.platformKey])
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(linkHandle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(22)
            .frame(width: 400)

        case .observation(let video):
            ObservationForm(
                creatorHandle: video?.handle ?? creator?.primaryAccount?.handle ?? "",
                video: video
            ) { data in
                try await record(data)
            }

        case .commandPalette:
            CommandPaletteSheet(
                allTerms: keptNiches + researchSearchTerms,
                savedNiches: savedNiches,
                library: library
            ) { action in
                switch action {
                case .route(let target, _, _):
                    navigate(to: target)
                case .topic(let term, _, _):
                    navigate(to: .topic(term))
                case .creator(let id, _, _):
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
                onImportPosts: { posts, topic, source, sessionMode, sessionLabel in
                    try await importNichePosts(posts, topic: topic, source: source, sessionMode: sessionMode, sessionLabel: sessionLabel)
                },
                onFetchFollowers: { platform, handles in
                    try await fetchAndSaveFollowers(platform: platform, handles: handles)
                },
                latestLibrary: { library }
            )
        }
    }

    @ViewBuilder private var detailContent: some View {
        switch route {
        case .help:
            HelpView(mediaFolder: library.mediaFolder)
        case .analyticsHelp:
            AnalyticsHelpView()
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
                        adPlatform = video.platform == "youtube" ? .youtube : .tiktok
                        adTopic = video.topic
                        navigate(to: .adExplorer)
                    } else {
                        navigate(to: .allVideos)
                        filter = GalleryFilter(searchTerm: video.topic)
                        selected = video.id
                    }
                }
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
                }
            )
        case .nicheExplorer:
            NicheExplorerView(
                library: library,
                query: $nicheQuery,
                platformFilter: $nichePlatform,
                onImport: { posts, topic, source, sessionMode, sessionLabel in
                    try await importNichePosts(posts, topic: topic, source: source, sessionMode: sessionMode, sessionLabel: sessionLabel)
                },
                onSaveNiche: { query, platform, sessionMode, sessionLabel, suggestions, users in
                    try await saveNicheMetadata(query: query, platform: platform, sessionMode: sessionMode, sessionLabel: sessionLabel, suggestions: suggestions, users: users)
                },
                onSetTracking: { handle, platform, content, ads in
                    try await setTrackingAsync(handle: handle, platform: platform, content: content, ads: ads)
                }
            )
        case .adExplorer:
            AdExplorerView(
                library: library,
                platformFilter: $adPlatform,
                selectedTopic: $adTopic,
                onDownloadAd: { url, topic, cookiePath in
                    try await downloadAd(url: url, topic: topic, cookieFile: cookiePath)
                },
                onAttachMovie: { postID, movieURL in
                    run(["attach-movie", postID, movieURL.path])
                },
                onTagVideo: { video, brand, format, hook, cta, deconstruction in
                    try await tagVideo(video, brand: brand, format: format, hook: hook, cta: cta, deconstruction: deconstruction)
                },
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
                            if !trimmed.isEmpty {
                                args += ["--notes", trimmed]
                            }
                            run(args)
                        },
                        onLinkPlatform: {
                            linkHandle = ""
                            linkPlatform = creator.accounts.contains { $0.platform == "tiktok" } ? .youtube : .tiktok
                            activeSheet = .linkAccount(creator)
                        },
                        onSetTracking: { content, ads in
                            if let primary = creator.primaryAccount {
                                run([
                                    "set-tracking", primary.handle,
                                    "--platform", primary.platform,
                                    "--content", content ? "true" : "false",
                                    "--ads", ads ? "true" : "false",
                                ])
                            }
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
                          attach: { chooseFile(types: [.movie], startingIn: library.mediaFolder) { run(["attach-movie", video.postId, $0.path, "--platform", video.platform]) } },
                          toggleAd: { state in
                              Task {
                                  do {
                                      try await setAdOverrideAsync(video, state: state)
                                  } catch {
                                      self.error = error.localizedDescription
                                  }
                              }
                          })
                    .inspectorColumnWidth(min: 250, ideal: 295, max: 360)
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
            let availability = Dictionary(uniqueKeysWithValues: (playlist?.entries ?? []).map { ($0.postId, $0.saveAvailable) })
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
        let key = AnalyticsCore.normalizedTerm(term)
        guard !key.isEmpty else { return }
        if let thenRoute { route = thenRoute }
        Task {
            do {
                try await CatalogClient.setTopicState(term: key, state: state)
                try await reload()
            } catch {
                self.error = error.localizedDescription
            }
        }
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
        if adTopic?.caseInsensitiveCompare(term) == .orderedSame { adTopic = nil }
        run(["delete-topic", term])
    }

    private func downloadAd(url: String, topic: String?, cookieFile: String) async throws -> String {
        let path = try await CatalogClient.downloadAd(url: url, topic: topic, cookieFile: cookieFile)
        try await reload()
        return path
    }

    private func importNichePosts(_ posts: [NichePost], topic: String, source: String, sessionMode: String, sessionLabel: String?) async throws -> Int {
        let report = try await CatalogClient.recordChecks(
            posts: posts,
            topic: topic,
            source: source,
            sessionMode: sessionMode,
            sessionLabel: sessionLabel
        )
        try await reload()
        return report.saved
    }

    private func resolveYouTubeCreators(_ videos: [Video], topic: String) async throws -> Int {
        let resolved = await YouTubeLocalScraper.resolveCreatorHandles(for: videos.map(\.postId))
        guard !resolved.isEmpty else { return 0 }
        let posts: [NichePost] = videos.enumerated().compactMap { idx, video in
            guard let realHandle = resolved[video.postId] else { return nil }
            let url = AnalyticsCore.postURL(for: video)?.absoluteString ?? "https://www.youtube.com/watch?v=\(video.postId)"
            return NichePost(
                rank: idx + 1,
                platform: "youtube",
                postId: video.postId,
                handle: realHandle,
                sessionMode: video.effectiveSessionMode,
                sessionLabel: video.sessionLabel,
                caption: video.title ?? video.name,
                postUrl: url,
                thumbnailUrl: video.thumbnailUrl,
                publishedAt: video.publishedAt.map { Date(timeIntervalSince1970: $0) },
                hashtags: video.hashtags,
                views: video.views,
                likes: video.likes,
                comments: video.comments,
                shares: video.shares
            )
        }
        guard !posts.isEmpty else { return 0 }
        return try await importNichePosts(
            posts,
            topic: topic,
            source: "YouTube oEmbed creator lookup",
            sessionMode: "anonymous",
            sessionLabel: nil
        )
    }

    private func fetchAndSaveFollowers(platform: String, handles: [String]) async throws -> Int {
        let counts = await YouTubeLocalScraper.fetchCreatorFollowers(
            platform: platform,
            handles: handles,
            localBaseURL: FirecrawlKeyStore.loadLocalURL()
        )
        let saved = try await CatalogClient.setFollowersBatch(platform: platform, counts: counts)
        if saved > 0 { try await reload() }
        return saved
    }

    private func setAdOverrideAsync(_ video: Video, state: AdOverrideState) async throws {
        try await CatalogClient.setAdOverride(video: video, state: state)
        try await reload()
    }

    private func saveNicheMetadata(query: String, platform: String, sessionMode: String, sessionLabel: String?, suggestions: [String]?, users: [ScrapedNicheUser]?) async throws {
        try await CatalogClient.saveNicheMetadata(
            query: query,
            platform: platform,
            sessionMode: sessionMode,
            sessionLabel: sessionLabel,
            suggestions: suggestions,
            users: users
        )
        try await reload()
    }

    private func setTrackingAsync(handle: String, platform: String, content: Bool, ads: Bool) async throws {
        try await CatalogClient.setTracking(handle: handle, platform: platform, content: content, ads: ads)
        try await reload()
    }

    private func tagVideo(
        _ video: Video,
        brand: String?,
        format: String?,
        hook: String?,
        cta: String?,
        deconstruction: CreativeDeconstruction?
    ) async throws {
        try await CatalogClient.tagVideo(video, brand: brand, format: format, hook: hook, cta: cta, deconstruction: deconstruction)
        try await reload()
    }

    private func saveVideoComments(_ video: Video, comments: [ScrapedCommentItem]) async throws -> Int {
        let count = try await CatalogClient.saveComments(video: video, comments: comments)
        try await reload()
        return count
    }

    private func importPlaylist() {
        guard !loadState.isBusy else { return }
        activeSheet = nil
        loadState = .busy("Reading playlist metadata…")
        Task {
            defer { loadState = .ready }
            do {
                let data = try await CatalogTool.run(["import-playlist", playlistLink])
                let id = try JSONDecoder().decode(String.self, from: data)
                try await reload()
                navigate(to: .playlist(id))
            } catch { self.error = error.localizedDescription }
        }
    }

    private func downloadSelection(_ playlist: CatalogPlaylist) {
        let posts = visible.filter { chosen.contains($0.id) }
        guard !posts.isEmpty, !loadState.isBusy else { return }
        loadState = .busy("Starting downloads…")
        Task {
            defer { loadState = .ready }
            var errors = [String]()
            for (i, video) in posts.enumerated() {
                loadState = .busy("Downloading \(i + 1) of \(posts.count) · \(video.name)")
                do {
                    _ = try await CatalogTool.run(["download", playlist.id, video.postId])
                    chosen.remove(video.id)
                } catch { errors.append("\(video.name): \(error.localizedDescription)") }
            }
            do { try await reload() } catch { errors.append(error.localizedDescription) }
            if !errors.isEmpty { error = errors.joined(separator: "\n") }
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

    private func reload() async throws {
        var decoded = try await CatalogClient.fetchLibrary()

        // One-time migration of legacy UserDefaults saved/archived state into SQLite.
        let dbSaved = Set((decoded.savedNiches ?? []).map(AnalyticsCore.normalizedTerm))
        let dbArchived = Set((decoded.archivedTopics ?? []).map(AnalyticsCore.normalizedTerm))
        if !loadState.isLoaded && dbSaved.isEmpty && dbArchived.isEmpty {
            let legacySaved = SavedNicheStore.load()
            let legacyArchived = ArchivedTopicStore.load()
            if !legacySaved.isEmpty || !legacyArchived.isEmpty {
                for term in legacySaved {
                    try await CatalogClient.setTopicState(term: term, state: .saved)
                }
                for term in legacyArchived {
                    try await CatalogClient.setTopicState(term: term, state: .archived)
                }
                SavedNicheStore.save([])
                ArchivedTopicStore.save([])
                decoded = try await CatalogClient.fetchLibrary()
            }
        }

        library = decoded
        if let term = filter.searchTerm, !searchTerms.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
            filter.searchTerm = nil
        }
        if let tag = filter.hashtag, !tags.contains(tag) { filter.hashtag = nil }
        if !loadState.isLoaded {
            loadState = .ready
        }
    }

    private func record(_ data: Data) async throws {
        try await CatalogClient.recordRawCheck(data)
        try await reload()
    }

    private func checkFirecrawlHealth() {
        let baseURL = FirecrawlKeyStore.loadLocalURL()
        Task {
            let online = await FirecrawlHealthChecker.checkLocal(baseURL: baseURL)
            localFirecrawlOnline = online
            if online && BatchRefreshStore.isDueForBackgroundRefresh && !keptNiches.isEmpty {
                await runQuietBackgroundRefresh(baseURL: baseURL)
            }
        }
    }

    private func runQuietBackgroundRefresh(baseURL: String) async {
        let terms = keptNiches
        guard !terms.isEmpty, !loadState.isBusy else { return }
        loadState = .backgroundRefreshing("Auto-refreshing \(terms.count) kept niche(s)…")
        defer {
            if case .backgroundRefreshing = loadState {
                loadState = .ready
            }
        }
        var failures: [String] = []
        for term in terms {
            do {
                let ttPosts = try await FirecrawlLocalScraper.scrapeTopicVideos(topic: term, localBaseURL: baseURL)
                if !ttPosts.isEmpty {
                    _ = try await importNichePosts(ttPosts, topic: term, source: "Auto refresh TikTok", sessionMode: "anonymous", sessionLabel: nil)
                }
            } catch {
                failures.append("TikTok (\(term)): \(error.localizedDescription)")
            }
            do {
                let ytPosts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: term, localBaseURL: baseURL)
                if !ytPosts.isEmpty {
                    _ = try await importNichePosts(ytPosts, topic: term, source: "Auto refresh YouTube", sessionMode: "anonymous", sessionLabel: nil)
                }
            } catch {
                failures.append("YouTube (\(term)): \(error.localizedDescription)")
            }
        }
        BatchRefreshStore.recordRefreshNow()
        if !failures.isEmpty {
            error = "Auto-refresh completed with errors:\n" + failures.prefix(3).joined(separator: "\n")
        }
    }

    private func run(_ command: [String] = []) {
        guard !loadState.isBusy else { return }
        loadState = loadState.isLoaded ? .busy(nil) : .initialLoading
        Task {
            defer {
                switch loadState {
                case .initialLoading:
                    loadState = .uninitialized
                case .busy:
                    loadState = .ready
                case .uninitialized, .ready, .backgroundRefreshing:
                    break
                }
            }
            do {
                if !command.isEmpty { _ = try await CatalogTool.run(command) }
                try await reload()
            } catch { self.error = error.localizedDescription }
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker(video.platformLabel)
                    Text(video.name)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                    Text("@\(video.handle)")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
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
                    if let velocity = video.viewsPerDay { row("Velocity", "\(SwissNumber.compact(velocity))/day") }
                    if let days = video.daysActive, days > 0 { row("Tracked", "\(days)d") }
                    row("Session", video.sessionBadgeLabel)
                    row("Observed", checkDate(video.checkedAt))
                    if let date = video.publishedAt { row("Posted", checkDate(date)) }
                }

                SwissHairline()

                VStack(alignment: .leading, spacing: 7) {
                    SwissKicker("Metrics")
                    ForEach([("Views", video.views), ("Likes", video.likes), ("Comments", video.comments), ("Shares", video.shares)], id: \.0) { label, count in
                        row(label, count?.formatted() ?? "—")
                    }
                }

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
