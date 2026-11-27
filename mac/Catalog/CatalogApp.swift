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
    @State private var library = Library()
    @State private var filter = GalleryFilter()
    @State private var selected: String?
    @State private var showTrack = false
    @State private var showObservation = false
    @State private var editingVideo: Video?
    @State private var handle = ""
    @State private var showImport = false
    @State private var playlistLink = ""
    @State private var chosen = Set<String>()
    @State private var activity: String?
    @State private var busy = false
    @State private var loaded = false
    @State private var error: String?

    @State private var showNicheExplorer = false
    @State private var showAdExplorer = false
    @State private var showScorecard = false
    @State private var showCreatorPipeline = false
    @State private var showHookBank = false
    @State private var showCommandPalette = false
    @State private var showBatchRefresh = false
    @State private var showArchive = false
    @State private var showHelp = false
    @State private var showAnalyticsHelp = false
    @State private var localFirecrawlOnline: Bool? = nil
    @State private var selectedDashboardTerm: String?
    @State private var savedNiches: Set<String> = SavedNicheStore.load()
    @State private var archivedTopics: Set<String> = ArchivedTopicStore.load()
    @State private var nicheQuery = ""
    @State private var nichePlatform: NichePlatformFilter = .tiktok
    @State private var adPlatform: NichePlatformFilter = .tiktok
    @State private var adTopic: String?
    @State private var showLinkAccount = false
    @State private var linkHandle = ""
    @State private var linkPlatform: NichePlatformFilter = .youtube
    @State private var outreachNotesDraft = ""

    private var playlist: CatalogPlaylist? { library.playlists.first { $0.id == filter.playlistID } }
    private var sidebarID: String {
        if showHelp { return "help" }
        if showAnalyticsHelp { return "help-analytics" }
        if showArchive { return "archive" }
        if showCreatorPipeline { return "creator-pipeline" }
        if showHookBank { return "hook-bank" }
        if showScorecard { return "niche-scorecard" }
        if let term = selectedDashboardTerm {
            return archivedTopics.contains(term.lowercased()) ? "archive" : "term:" + term
        }
        if showNicheExplorer { return "niche-explorer" }
        if showAdExplorer { return "ad-explorer" }
        if filter.playlistID == nil, filter.creatorID == nil, let term = filter.searchTerm {
            return "term:" + term
        }
        return filter.playlistID.map { "playlist:" + $0 } ?? filter.creatorID.map { "creator:" + $0 } ?? ""
    }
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
            let key = $0.lowercased()
            return savedNiches.contains(key) && !archivedTopics.contains(key)
        }
    }
    private var researchSearchTerms: [String] {
        allSearchTerms.filter {
            let key = $0.lowercased()
            return !savedNiches.contains(key) && !archivedTopics.contains(key)
        }
    }
    private var archivedSearchTerms: [String] {
        allSearchTerms.filter { archivedTopics.contains($0.lowercased()) }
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
            List(selection: Binding(get: { sidebarID }, set: { selectSidebar($0 ?? "") })) {
                Section {
                    Label("All Videos", systemImage: "square.grid.2x2").tag("")
                    Label("Niche Explorer", systemImage: "magnifyingglass").tag("niche-explorer")
                    Label("Ad Explorer", systemImage: "megaphone").tag("ad-explorer")
                    Label("Creator Pipeline", systemImage: "person.2").tag("creator-pipeline")
                    Label("Hook & VoC Bank", systemImage: "text.quote").tag("hook-bank")
                } header: {
                    SwissKicker("Workspace")
                }
                if !keptNiches.isEmpty || !researchSearchTerms.isEmpty {
                    Section {
                        Label("Compare Niches", systemImage: "tablecells").tag("niche-scorecard")
                        ForEach(keptNiches, id: \.self) { term in
                            Label(term, systemImage: "star.fill").tag("term:" + term)
                        }
                    } header: {
                        SwissKicker("Niches")
                    }
                }
                if !researchSearchTerms.isEmpty {
                    Section {
                        ForEach(researchSearchTerms, id: \.self) { term in
                            Label(term, systemImage: "number").tag("term:" + term)
                        }
                    } header: {
                        SwissKicker("Search Terms")
                    }
                }
                if !library.playlists.isEmpty {
                    Section {
                        ForEach(library.playlists) { list in
                            Label(list.name, systemImage: "list.bullet").tag("playlist:" + list.id)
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
                        .tag("creator:" + item.id)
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
                    .tag("archive")
                    Label("How It Works", systemImage: "book").tag("help")
                    Label("Analytics & Scoring", systemImage: "chart.bar").tag("help-analytics")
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
                            showTrack = true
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
            if showHelp {
                HelpView(mediaFolder: library.mediaFolder)
            } else if showAnalyticsHelp {
                AnalyticsHelpView()
            } else if showCreatorPipeline {
                CreatorPipelineView(
                    library: library,
                    onOpenCreator: { creatorID in
                        selectSidebar("creator:" + creatorID)
                    },
                    onUpdateOutreach: { creatorID, status, notes in
                        var args = ["set-outreach", creatorID, "--status", status.rawValue]
                        if let notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            args += ["--notes", notes]
                        }
                        run(args)
                    },
                    onSetTracking: { handle, platform, content, ads in
                        try await setTrackingAsync(handle: handle, platform: platform, content: content, ads: ads)
                    }
                )
            } else if showHookBank {
                HookBankView(
                    library: library,
                    onOpenVideo: { video in
                        showHookBank = false
                        if video.isLikelyAd {
                            adPlatform = video.platform == "youtube" ? .youtube : .tiktok
                            adTopic = video.topic
                            showAdExplorer = true
                        } else {
                            filter = GalleryFilter(searchTerm: video.topic)
                            selected = video.id
                        }
                    }
                )
            } else if showScorecard {
                NicheScorecardView(
                    allTerms: keptNiches + researchSearchTerms,
                    savedNiches: savedNiches,
                    library: library,
                    onOpenDashboard: { term in
                        showScorecard = false
                        selectedDashboardTerm = term
                    },
                    onToggleSavedNiche: { term in
                        toggleSavedNiche(term)
                    },
                    onBatchRefresh: {
                        showBatchRefresh = true
                    }
                )
            } else if showArchive {
                ArchivedDashboardsView(
                    archivedTerms: archivedSearchTerms,
                    library: library,
                    onOpen: { term in
                        showArchive = false
                        selectedDashboardTerm = term
                    },
                    onRestore: { term in
                        restoreTopic(term)
                    },
                    onDelete: { term in
                        deleteTopic(term)
                    }
                )
            } else if let term = selectedDashboardTerm {
                let normalized = term.lowercased()
                SearchTermDashboardView(
                    term: term,
                    isSavedNiche: savedNiches.contains(normalized),
                    isArchived: archivedTopics.contains(normalized),
                    library: library,
                    onToggleSavedNiche: {
                        toggleSavedNiche(term)
                    },
                    onArchive: {
                        archiveTopic(term)
                    },
                    onRestore: {
                        restoreTopic(term)
                    },
                    onDelete: {
                        deleteTopic(term)
                    },
                    onOpenNicheExplorer: { queryTerm, platform in
                        nichePlatform = platform
                        nicheQuery = queryTerm
                        selectedDashboardTerm = nil
                        showAdExplorer = false
                        showHelp = false
                        showNicheExplorer = true
                    },
                    onOpenAdExplorer: { queryTerm, platform in
                        adPlatform = platform
                        adTopic = queryTerm
                        selectedDashboardTerm = nil
                        showNicheExplorer = false
                        showHelp = false
                        showAdExplorer = true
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
            } else if showNicheExplorer {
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
            } else if showAdExplorer {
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
            } else {
                galleryDetailView
            }
        }
        .frame(minWidth: 680, maxWidth: .infinity, minHeight: 460, maxHeight: .infinity)
        .toolbar {
            Button("Jump (⌘K)", systemImage: "command") { showCommandPalette = true }
                .keyboardShortcut("k", modifiers: .command)
                .help("Open Command Palette (⌘K)")
            Button("Refresh All", systemImage: "arrow.trianglehead.2.clockwise.rotate.90") { showBatchRefresh = true }
                .labelStyle(.titleAndIcon)
                .help("Batch refresh saved niches and tracked creators")
            Menu {
                Button("Import TikTok Playlist…", systemImage: "link.badge.plus") { showImport = true }
                    .keyboardShortcut("i")
                Button("Record Video Observation…", systemImage: "plus.rectangle") { editingVideo = nil; showObservation = true }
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
        .disabled(busy)
        .task {
            if !loaded { run() }
            checkFirecrawlHealth()
        }
        .onChange(of: visible.map(\.id)) { _, ids in
            chosen.formIntersection(ids)
            if let selected, !ids.contains(selected) { self.selected = nil }
        }
        .sheet(isPresented: $showImport) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Import TikTok playlist").font(.title2.bold())
                TextField("Playlist link", text: $playlistLink, prompt: Text("Paste a TikTok creator playlist URL"))
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { showImport = false }
                    Button("Import playlist") { importPlaylist() }.keyboardShortcut(.defaultAction)
                        .disabled(playlistLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(22).frame(width: 470)
        }
        .sheet(isPresented: $showTrack) {
            Form {
                TextField("Creator handle", text: $handle).onSubmit { track() }
                HStack {
                    Button("Cancel", role: .cancel) { showTrack = false }
                    Button("Track creator") { track() }.disabled(handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }.padding(22).frame(width: 340)
        }
        .sheet(isPresented: $showLinkAccount) {
            if let creator {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Link Platform Account to \(creator.displayName)").font(.title3.bold())
                    Picker("Platform", selection: $linkPlatform) {
                        ForEach(NichePlatformFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("Handle (e.g. @asl_for_teens)", text: $linkHandle)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Spacer()
                        Button("Cancel", role: .cancel) { showLinkAccount = false }
                        Button("Link account") {
                            showLinkAccount = false
                            run(["link-account", creator.id, linkHandle, "--platform", linkPlatform.platformKey])
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(linkHandle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(22)
                .frame(width: 400)
            }
        }
        .sheet(isPresented: $showObservation) {
            ObservationForm(
                creatorHandle: editingVideo?.handle ?? creator?.primaryAccount?.handle ?? "",
                video: editingVideo
            ) { data in
                try await record(data)
            }
        }
        .sheet(isPresented: $showCommandPalette) {
            CommandPaletteSheet(
                allTerms: keptNiches + researchSearchTerms,
                savedNiches: savedNiches,
                library: library
            ) { action in
                switch action {
                case .workspace(let id, _, _):
                    selectSidebar(id)
                case .topic(let term, _, _):
                    selectSidebar("term:" + term)
                case .creator(let id, _, _):
                    selectSidebar("creator:" + id)
                case .scrapeQuery(let term):
                    nicheQuery = term
                    selectSidebar("niche-explorer")
                    nicheQuery = term
                case .batchRefresh:
                    showBatchRefresh = true
                }
            }
        }
        .sheet(isPresented: $showBatchRefresh) {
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
        .alert("Catalog error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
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
                            showLinkAccount = true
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

                if let activity {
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
                          record: { editingVideo = video; showObservation = true },
                          attach: { chooseFile(types: [.movie], startingIn: library.mediaFolder) { run(["attach-movie", video.postId, $0.path, "--platform", video.platform]) } },
                          toggleAd: { state in
                              Task { try? await setAdOverrideAsync(video, state: state) }
                          })
                    .inspectorColumnWidth(min: 250, ideal: 295, max: 360)
            }
        }
    }

    @ViewBuilder private var gallery: some View {
        if !loaded && busy {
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

    private func selectSidebar(_ value: String) {
        showHelp = false
        showAnalyticsHelp = false
        showScorecard = false
        showCreatorPipeline = false
        showHookBank = false
        showArchive = false
        if value == "creator-pipeline" {
            showCreatorPipeline = true
            selectedDashboardTerm = nil
            showNicheExplorer = false
            showAdExplorer = false
            selected = nil
            return
        }
        if value == "hook-bank" {
            showHookBank = true
            selectedDashboardTerm = nil
            showNicheExplorer = false
            showAdExplorer = false
            selected = nil
            return
        }
        if value == "help" {
            showHelp = true
            selectedDashboardTerm = nil
            showNicheExplorer = false
            showAdExplorer = false
            selected = nil
            return
        }
        if value == "help-analytics" {
            showAnalyticsHelp = true
            selectedDashboardTerm = nil
            showNicheExplorer = false
            showAdExplorer = false
            selected = nil
            return
        }
        if value == "niche-scorecard" {
            showScorecard = true
            selectedDashboardTerm = nil
            showNicheExplorer = false
            showAdExplorer = false
            selected = nil
            return
        }
        if value == "archive" {
            showArchive = true
            selectedDashboardTerm = nil
            showNicheExplorer = false
            showAdExplorer = false
            selected = nil
            return
        }
        if value == "niche-explorer" {
            selectedDashboardTerm = nil
            showNicheExplorer = true
            showAdExplorer = false
            nicheQuery = ""
            selected = nil
            return
        }
        if value == "ad-explorer" {
            selectedDashboardTerm = nil
            showAdExplorer = true
            showNicheExplorer = false
            adTopic = nil
            selected = nil
            return
        }
        if value.hasPrefix("term:") {
            showNicheExplorer = false
            showAdExplorer = false
            selectedDashboardTerm = String(value.dropFirst("term:".count))
            selected = nil
            return
        }
        selectedDashboardTerm = nil
        showNicheExplorer = false
        showAdExplorer = false
        if value.hasPrefix("playlist:") {
            filter.playlistID = String(value.dropFirst("playlist:".count))
            filter.creatorID = nil
            filter.searchTerm = nil
        } else if value.hasPrefix("creator:") {
            filter.playlistID = nil
            filter.creatorID = String(value.dropFirst("creator:".count))
            filter.searchTerm = nil
        } else {
            filter.playlistID = nil
            filter.creatorID = nil
            filter.searchTerm = nil
        }
        chosen.removeAll()
        if let tag = filter.hashtag, !tags.contains(tag) { filter.hashtag = nil }
    }

    private func toggleSavedNiche(_ term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        let nextState: String
        if savedNiches.contains(key) {
            savedNiches.remove(key)
            nextState = "active"
        } else {
            savedNiches.insert(key)
            archivedTopics.remove(key)
            nextState = "saved"
        }
        SavedNicheStore.save(savedNiches)
        ArchivedTopicStore.save(archivedTopics)
        Task {
            _ = try? await CatalogTool.run(["set-topic-state", key, "--state", nextState])
            try? await reload()
        }
    }

    private func archiveTopic(_ term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        savedNiches.remove(key)
        SavedNicheStore.save(savedNiches)
        archivedTopics.insert(key)
        ArchivedTopicStore.save(archivedTopics)
        if selectedDashboardTerm?.caseInsensitiveCompare(term) == .orderedSame {
            selectedDashboardTerm = nil
            showArchive = true
        }
        Task {
            _ = try? await CatalogTool.run(["set-topic-state", key, "--state", "archived"])
            try? await reload()
        }
    }

    private func restoreTopic(_ term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        archivedTopics.remove(key)
        ArchivedTopicStore.save(archivedTopics)
        showArchive = false
        selectedDashboardTerm = term
        Task {
            _ = try? await CatalogTool.run(["set-topic-state", key, "--state", "active"])
            try? await reload()
        }
    }

    private func deleteTopic(_ term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        savedNiches.remove(key)
        SavedNicheStore.save(savedNiches)
        archivedTopics.remove(key)
        ArchivedTopicStore.save(archivedTopics)
        if selectedDashboardTerm?.caseInsensitiveCompare(term) == .orderedSame {
            selectedDashboardTerm = nil
        }
        if nicheQuery.caseInsensitiveCompare(term) == .orderedSame {
            nicheQuery = ""
        }
        if adTopic?.caseInsensitiveCompare(term) == .orderedSame {
            adTopic = nil
        }
        run(["delete-topic", term])
    }

    private func downloadAd(url: String, topic: String?, cookieFile: String) async throws -> String {
        var args = ["download-url", url, "--cookie-file", cookieFile, "--ad"]
        if let topic, !topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["--topic", topic]
        }
        let data = try await CatalogTool.run(args)
        try await reload()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func importNichePosts(_ posts: [NichePost], topic: String, source: String, sessionMode: String, sessionLabel: String?) async throws -> Int {
        guard !posts.isEmpty else { return 0 }
        let now = Int64(Date().timeIntervalSince1970)
        var checks: [[String: Any]] = []
        checks.reserveCapacity(posts.count)
        for post in posts {
            var video: [String: Any] = [
                "postId": post.postId,
                "title": post.displayTitle,
                "topic": topic,
                "hashtags": post.hashtags,
            ]
            if post.platform == "youtube" {
                let isShort = post.postUrl.contains("/shorts/")
                    || post.handle.lowercased() == "youtube_shorts"
                    || post.hashtags.contains("shorts")
                    || post.caption.lowercased().contains("#shorts")
                video["creativeFormat"] = isShort ? "YouTube Short" : "YouTube Long-Form"
            }
            if let published = post.publishedAt {
                let ts = Int64(published.timeIntervalSince1970)
                if ts > 0 && ts <= now { video["publishedAt"] = ts }
            }
            if let thumb = post.thumbnailUrl, thumb.hasPrefix("https://") {
                video["thumbnailUrl"] = thumb
            }
            if let likes = post.likes, likes >= 0 { video["likes"] = likes }
            if let comments = post.comments, comments >= 0 { video["comments"] = comments }
            if let shares = post.shares, shares >= 0 { video["shares"] = shares }
            if let views = post.views, views >= 0 { video["views"] = views }

            var check: [String: Any] = [
                "platform": post.platform,
                "creator": post.handle,
                "singlePost": true,
                "checkedAt": now,
                "status": "complete",
                "source": source,
                "sessionMode": sessionMode,
                "videos": [video],
            ]
            if let sessionLabel, !sessionLabel.isEmpty {
                check["sessionLabel"] = sessionLabel
            }
            checks.append(check)
        }
        let data = try JSONSerialization.data(withJSONObject: checks)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        let out = try await CatalogTool.run(["record-checks", file.path])
        let count = Int(String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? checks.count
        try await reload()
        return count
    }

    private func resolveYouTubeCreators(_ videos: [Video], topic: String) async throws -> Int {
        let ids = videos.map(\.postId)
        let resolved = await YouTubeLocalScraper.resolveCreatorHandles(for: ids)
        guard !resolved.isEmpty else { return 0 }
        var posts: [NichePost] = []
        for (idx, video) in videos.enumerated() {
            guard let realHandle = resolved[video.postId] else { continue }
            let url = video.isYouTubeShort
                ? "https://www.youtube.com/shorts/\(video.postId)"
                : "https://www.youtube.com/watch?v=\(video.postId)"
            posts.append(NichePost(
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
            ))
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
        let localURL = FirecrawlKeyStore.loadLocalURL()
        let counts = await YouTubeLocalScraper.fetchCreatorFollowers(
            platform: platform,
            handles: handles,
            localBaseURL: localURL
        )
        guard !counts.isEmpty else { return 0 }
        let entries: [[String: Any]] = counts.map { ["handle": $0.key, "followers": $0.value] }
        let payload: [String: Any] = ["platform": platform, "entries": entries]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        let out = try await CatalogTool.run(["set-followers-batch", file.path])
        let saved = Int(String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? counts.count
        if saved > 0 {
            try await reload()
        }
        return saved
    }

    private func setAdOverrideAsync(_ video: Video, state: String) async throws {
        _ = try await CatalogTool.run([
            "set-ad-override", video.postId,
            "--platform", video.platform,
            "--state", state,
        ])
        try await reload()
    }

    private func saveNicheMetadata(query: String, platform: String, sessionMode: String, sessionLabel: String?, suggestions: [String]?, users: [ScrapedNicheUser]?) async throws {
        var payload: [String: Any] = ["platform": platform, "query": query, "sessionMode": sessionMode]
        if let sessionLabel, !sessionLabel.isEmpty { payload["sessionLabel"] = sessionLabel }
        if let suggestions { payload["suggestions"] = suggestions }
        if let users {
            payload["creators"] = users.map { user -> [String: Any] in
                var obj: [String: Any] = ["handle": user.handle]
                if let displayName = user.displayName { obj["displayName"] = displayName }
                if let followers = user.followers { obj["followers"] = followers }
                if let bio = user.bio { obj["bio"] = bio }
                return obj
            }
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        _ = try await CatalogTool.run(["niche-save", file.path])
        try await reload()
    }

    private func setTrackingAsync(handle: String, platform: String, content: Bool, ads: Bool) async throws {
        _ = try await CatalogTool.run([
            "set-tracking", handle,
            "--platform", platform,
            "--content", content ? "true" : "false",
            "--ads", ads ? "true" : "false",
        ])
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
        var args = ["tag-video", video.postId, "--platform", video.platform]
        if let brand, !brand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { args += ["--brand", brand] }
        if let format, !format.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { args += ["--format", format] }
        if let hook, !hook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { args += ["--hook", hook] }
        if let cta, !cta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { args += ["--cta", cta] }
        var tempFile: URL?
        if let deconstruction {
            let data = try JSONEncoder().encode(deconstruction)
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
            try data.write(to: url)
            tempFile = url
            args += ["--deconstruction-file", url.path]
        }
        defer { if let tempFile { try? FileManager.default.removeItem(at: tempFile) } }
        _ = try await CatalogTool.run(args)
        try await reload()
    }

    private func saveVideoComments(_ video: Video, comments: [ScrapedCommentItem]) async throws -> Int {
        let payload: [String: Any] = [
            "platform": video.platform,
            "postId": video.postId,
            "comments": comments.map { item -> [String: Any] in
                var obj: [String: Any] = ["text": item.text]
                if let author = item.author { obj["author"] = author }
                if let likes = item.likes { obj["likes"] = likes }
                return obj
            },
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        let out = try await CatalogTool.run(["save-comments", file.path])
        try await reload()
        return Int(String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? comments.count
    }

    private func importPlaylist() {
        showImport = false
        showHelp = false
        selectedDashboardTerm = nil
        showNicheExplorer = false
        showAdExplorer = false
        busy = true
        activity = "Reading playlist metadata…"
        Task {
            defer { busy = false; activity = nil }
            do {
                let data = try await CatalogTool.run(["import-playlist", playlistLink])
                let id = try JSONDecoder().decode(String.self, from: data)
                try await reload()
                filter = GalleryFilter(playlistID: id)
                chosen.removeAll()
                selected = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func downloadSelection(_ playlist: CatalogPlaylist) {
        let posts = visible.filter { chosen.contains($0.id) }
        guard !posts.isEmpty, !busy else { return }
        busy = true
        Task {
            defer { busy = false; activity = nil }
            var errors = [String]()
            for (i, video) in posts.enumerated() {
                activity = "Downloading \(i + 1) of \(posts.count) · \(video.name)"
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
        showTrack = false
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
        let data = try await CatalogTool.run(["library"])
        let decoded = try JSONDecoder().decode(Library.self, from: data)
        library = decoded

        // Sync saved niches & archived topics with SQLite, migrating any legacy UserDefaults entries once.
        let dbSaved = Set((decoded.savedNiches ?? []).map { $0.lowercased() })
        let dbArchived = Set((decoded.archivedTopics ?? []).map { $0.lowercased() })
        if !loaded && dbSaved.isEmpty && dbArchived.isEmpty && (!savedNiches.isEmpty || !archivedTopics.isEmpty) {
            for term in savedNiches {
                _ = try? await CatalogTool.run(["set-topic-state", term, "--state", "saved"])
            }
            for term in archivedTopics {
                _ = try? await CatalogTool.run(["set-topic-state", term, "--state", "archived"])
            }
        } else if !dbSaved.isEmpty || !dbArchived.isEmpty || loaded {
            savedNiches = dbSaved
            archivedTopics = dbArchived
            SavedNicheStore.save(savedNiches)
            ArchivedTopicStore.save(archivedTopics)
        }

        if let term = filter.searchTerm, !searchTerms.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
            filter.searchTerm = nil
        }
        if let tag = filter.hashtag, !tags.contains(tag) { filter.hashtag = nil }
        loaded = true
    }

    private func record(_ data: Data) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        _ = try await CatalogTool.run(["record-check", file.path])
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
        guard !terms.isEmpty else { return }
        activity = "Auto-refreshing \(terms.count) kept niche(s)…"
        defer { activity = nil }
        for term in terms {
            if let ttPosts = try? await FirecrawlLocalScraper.scrapeTopicVideos(topic: term, localBaseURL: baseURL),
               !ttPosts.isEmpty {
                _ = try? await importNichePosts(ttPosts, topic: term, source: "Auto refresh TikTok", sessionMode: "anonymous", sessionLabel: nil)
            }
            if let ytPosts = try? await YouTubeLocalScraper.scrapeTopicVideos(topic: term, localBaseURL: baseURL),
               !ytPosts.isEmpty {
                _ = try? await importNichePosts(ytPosts, topic: term, source: "Auto refresh YouTube", sessionMode: "anonymous", sessionLabel: nil)
            }
        }
        BatchRefreshStore.recordRefreshNow()
    }

    private func run(_ command: [String] = []) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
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
    let toggleAd: (String) -> Void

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
                    if video.platform == "tiktok", let url = URL(string: "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)") {
                        Link("Open on TikTok ↗", destination: url)
                            .font(SwissFont.microStrong)
                            .foregroundStyle(SwissColor.ink)
                    } else if video.platform == "youtube", let url = URL(string: "https://www.youtube.com/watch?v=\(video.postId)") {
                        Link("Open on YouTube ↗", destination: url)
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
                            toggleAd(video.isLikelyAd ? "organic" : "ad")
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        if video.adOverride != nil {
                            Button("Auto") { toggleAd("auto") }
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
