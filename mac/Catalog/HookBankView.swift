import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum HookBankTab: String, CaseIterable, Identifiable {
    case hooks = "Deconstructed Hooks"
    case opportunities = "Opportunities"
    case voc = "Voice of Customer"

    var id: String { rawValue }
}

struct HookBankView: View {
    let library: Library
    let onOpenVideo: (Video) -> Void
    var onSendToVideoCreator: ((VideoCreatorSeed) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeTab: HookBankTab = .hooks
    @State private var selectedTopic: String? = nil
    @State private var selectedHookType: String? = nil
    @State private var selectedOpportunityCategory: OpportunityCategory? = nil
    @State private var selectedEntityFilter: String? = nil
    @State private var searchText = ""
    @State private var copiedCommentID: String? = nil
    @State private var exportStatus: String? = nil

    private var hookVideos: [Video] {
        library.videos.filter {
            $0.hookType != nil || $0.parsedDeconstruction != nil || $0.ctaText != nil || $0.brand != nil
        }
    }

    private var allTopics: [String] {
        Array(Set(library.videos.compactMap(\.topic).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }

    private var allHookTypes: [String] {
        let types = hookVideos.compactMap { $0.hookType ?? $0.parsedDeconstruction?.hookType }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(Set(types)).sorted()
    }

    private var filteredHookVideos: [Video] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hookVideos.filter { v in
            if let selectedTopic, v.topic?.caseInsensitiveCompare(selectedTopic) != .orderedSame { return false }
            let hType = v.hookType ?? v.parsedDeconstruction?.hookType
            if let selectedHookType, hType?.caseInsensitiveCompare(selectedHookType) != .orderedSame { return false }
            if q.isEmpty { return true }
            let haystack = [
                v.name, v.handle.rawValue, v.brand ?? "", hType ?? "", v.ctaText ?? "",
                v.parsedDeconstruction?.hookSummary ?? "",
                v.parsedDeconstruction?.marketingAngle ?? "",
                v.parsedDeconstruction?.onScreenHookText.joined(separator: " ") ?? "",
            ].joined(separator: " ").lowercased()
            return haystack.contains(q)
        }
        .sorted { ($0.views ?? -1) > ($1.views ?? -1) }
    }

    private var filteredComments: [(video: Video, comment: SavedComment)] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results: [(video: Video, comment: SavedComment)] = []
        for video in library.videos {
            if let selectedTopic, video.topic?.caseInsensitiveCompare(selectedTopic) != .orderedSame { continue }
            for comment in video.usableComments {
                if !q.isEmpty && !comment.text.lowercased().contains(q) && !video.handle.canonical.contains(q) {
                    continue
                }
                results.append((video: video, comment: comment))
            }
        }
        return results.sorted { ($0.comment.likes ?? -1) > ($1.comment.likes ?? -1) }
    }

    private var globalOpportunityReport: OpportunityAnalysisReport {
        let scoped = library.videos.filter { video in
            guard let selectedTopic else { return true }
            return video.topic?.caseInsensitiveCompare(selectedTopic) == .orderedSame
        }
        return CommentOpportunityAnalyzer.analyze(
            videos: scoped,
            customKeywords: library.customKeywords(forTerm: selectedTopic)
        )
    }

    private var filteredOpportunities: [OpportunityCommentMatch] {
        let report = globalOpportunityReport
        let base: [OpportunityCommentMatch] = selectedOpportunityCategory.map { report.matches(for: $0) } ?? report.allMatches
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return base.filter { match in
            if let selectedEntityFilter,
               !match.mentionedEntities.contains(where: { $0.lowercased() == selectedEntityFilter }) {
                return false
            }
            if q.isEmpty { return true }
            return match.commentText.lowercased().contains(q)
                || match.matchedTrigger.lowercased().contains(q)
                || match.videoHandle.canonical.contains(q)
                || (match.videoTopic?.lowercased().contains(q) == true)
                || match.mentionedEntities.contains { $0.lowercased().contains(q) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        SwissKicker("SWIPE FILE")
                        Text("Hook & Opportunity Bank")
                            .font(SwissFont.displayTitle)
                            .tracking(-0.5)
                            .foregroundStyle(SwissColor.ink)
                    }
                    Spacer()
                    if activeTab == .opportunities && globalOpportunityReport.totalSignals > 0 {
                        HStack(spacing: 6) {
                            Button("Export CSV") {
                                let csv = ResearchExporter.opportunityReportCSV(globalOpportunityReport)
                                if let name = ResearchExporter.saveText(csv, defaultFilename: "opportunities.csv", fileType: .commaSeparatedText) {
                                    flashExportStatus("Exported \(name).")
                                }
                            }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))

                            Button("Export .md") {
                                let md = ResearchExporter.opportunityReportMarkdown(
                                    globalOpportunityReport,
                                    scopeLabel: selectedTopic ?? "All Niches"
                                )
                                if let name = ResearchExporter.saveText(md, defaultFilename: "opportunities.md", fileType: .plainText) {
                                    flashExportStatus("Exported \(name).")
                                }
                            }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        }
                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                    SwissSearchField(
                        placeholder: "Search hooks, opportunities, mentions…",
                        text: $searchText,
                        width: 260
                    )
                }
                .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: activeTab)

                HStack(alignment: .bottom, spacing: 16) {
                    SwissUnderlineTabs(
                        items: [
                            SwissUnderlineTabItem(HookBankTab.hooks, label: "Deconstructed Hooks", count: filteredHookVideos.count),
                            SwissUnderlineTabItem(HookBankTab.opportunities, label: "Opportunities", count: filteredOpportunities.count),
                            SwissUnderlineTabItem(HookBankTab.voc, label: "Voice of Customer", count: filteredComments.count),
                        ],
                        selection: $activeTab
                    )
                    Spacer()
                    if let exportStatus {
                        Text(exportStatus)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.positive)
                            .padding(.bottom, 5)
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                    HStack(spacing: 8) {
                        if !allTopics.isEmpty {
                            Picker("Topic", selection: $selectedTopic) {
                                Text("All topics").tag(String?.none)
                                ForEach(allTopics, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 145)
                        }
                        if activeTab == .hooks && !allHookTypes.isEmpty {
                            Picker("Hook Type", selection: $selectedHookType) {
                                Text("All hook types").tag(String?.none)
                                ForEach(allHookTypes, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 155)
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .background(SwissColor.surface)

            SwissHairline()

            if activeTab == .hooks {
                if filteredHookVideos.isEmpty {
                    emptyState(
                        kicker: "NO HOOKS YET",
                        title: "No deconstructed or tagged hooks yet",
                        detail: "Tag ads or run Deconstruct (OCR + AI) in Ad Explorer to build your searchable hook & CTA bank."
                    )
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            SwissTableHeaderRow {
                                Text("HOOK / OCR / ANGLE").frame(maxWidth: .infinity, alignment: .leading)
                                Text("TYPE / FORMAT").frame(width: 165, alignment: .leading)
                                Text("CTA").frame(width: 160, alignment: .leading)
                                Text("VIEWS").frame(width: 68, alignment: .trailing)
                                Text("").frame(width: 54, alignment: .trailing)
                            }

                            ForEach(filteredHookVideos) { video in
                                let decon = video.parsedDeconstruction
                                let hookLabel = video.hookType ?? decon?.hookType
                                let cta = video.ctaText ?? decon?.cta

                                HStack(alignment: .top, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(decon?.hookSummary ?? video.name)
                                            .font(SwissFont.bodyStrong)
                                            .foregroundStyle(SwissColor.ink)
                                        HStack(spacing: 6) {
                                            Text("@\(video.handle)")
                                                .font(SwissFont.micro)
                                                .foregroundStyle(SwissColor.inkSecondary)
                                            if let brand = video.brand {
                                                SwissTag(brand, tone: .ink)
                                            }
                                            if let topic = video.topic {
                                                SwissTag(topic)
                                            }
                                        }
                                        if let ocr = decon?.onScreenHookText, !ocr.isEmpty {
                                            Text("0–3s OCR: \(ocr.prefix(4).joined(separator: " · "))")
                                                .font(SwissFont.micro)
                                                .foregroundStyle(SwissColor.inkSecondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 4) {
                                        if let hookLabel {
                                            SwissTag(hookLabel, tone: .accent)
                                        }
                                        if let fmt = video.marketingFormat ?? decon?.creativeFormat {
                                            Text(fmt).font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary)
                                        }
                                    }
                                    .frame(width: 165, alignment: .leading)

                                    Text(cta?.isEmpty == false ? cta! : "—")
                                        .font(SwissFont.micro)
                                        .foregroundStyle(cta != nil ? SwissColor.ink : SwissColor.inkTertiary)
                                        .lineLimit(2)
                                        .frame(width: 160, alignment: .leading)

                                    Text(video.views.map { SwissNumber.compact($0) } ?? "—")
                                        .font(SwissFont.tabularStrong)
                                        .foregroundStyle(SwissColor.ink)
                                        .frame(width: 68, alignment: .trailing)

                                    HStack(spacing: 6) {
                                        if let onSendToVideoCreator {
                                            Button("Teaser") {
                                                let copy = [
                                                    decon?.onScreenHookText.prefix(3).joined(separator: " "),
                                                    decon?.hookSummary ?? video.title,
                                                    cta.map { "CTA: \($0)" },
                                                ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                                                 .filter { !$0.isEmpty }
                                                 .joined(separator: "\n")
                                                onSendToVideoCreator(
                                                    VideoCreatorSeed(
                                                        copy: copy.isEmpty ? video.name : copy,
                                                        topic: video.topic,
                                                        sourceVideoPath: video.moviePath
                                                    )
                                                )
                                            }
                                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                        }
                                        Button("View") { onOpenVideo(video) }
                                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                    }
                                }
                                .padding(.vertical, 10)
                                .swissRowHover()
                                SwissHairline()
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if activeTab == .opportunities {
                opportunitiesTabBody
            } else {
                if filteredComments.isEmpty {
                    emptyState(
                        kicker: "NO COMMENTS YET",
                        title: "No mined comments yet",
                        detail: "Use Mine VoC in the Ad Inspector to collect buyer objections and verbatim hook phrases."
                    )
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(filteredComments.prefix(100).enumerated()), id: \.offset) { _, entry in
                                HStack(alignment: .top, spacing: 12) {
                                    Rectangle()
                                        .fill(SwissColor.hairline)
                                        .frame(width: 2)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("“\(entry.comment.text)”")
                                            .font(SwissFont.body)
                                            .foregroundStyle(SwissColor.ink)
                                            .textSelection(.enabled)
                                        HStack(spacing: 8) {
                                            Text("on @\(entry.video.handle)")
                                                .font(SwissFont.micro)
                                                .foregroundStyle(SwissColor.inkSecondary)
                                            if let topic = entry.video.topic {
                                                SwissTag(topic)
                                            }
                                            if let likes = entry.comment.likes, likes > 0 {
                                                Text("\(SwissNumber.compact(likes)) likes")
                                                    .font(SwissFont.microTabular)
                                                    .foregroundStyle(SwissColor.inkTertiary)
                                            }
                                        }
                                    }
                                    Spacer()
                                    if let onSendToVideoCreator {
                                        Button("Teaser") {
                                            onSendToVideoCreator(
                                                VideoCreatorSeed(
                                                    copy: entry.comment.text,
                                                    topic: entry.video.topic,
                                                    sourceVideoPath: entry.video.moviePath
                                                )
                                            )
                                        }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                    }
                                    let isCopied = copiedCommentID == entry.comment.id
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(entry.comment.text, forType: .string)
                                        let id = entry.comment.id
                                        withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                            copiedCommentID = id
                                        }
                                        Task { @MainActor in
                                            try? await Task.sleep(for: .milliseconds(1600))
                                            if copiedCommentID == id {
                                                withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                                    copiedCommentID = nil
                                                }
                                            }
                                        }
                                    } label: {
                                        Text(isCopied ? "Copied" : "Copy")
                                            .frame(minWidth: 42)
                                            .contentTransition(.opacity)
                                    }
                                    .buttonStyle(SwissOutlineButtonStyle(active: isCopied, compact: true))
                                }
                                .padding(.vertical, 4)
                                .swissRowHover()
                                .fixedSize(horizontal: false, vertical: true)
                                SwissHairline()
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(SwissColor.canvas)
        .navigationTitle("Hook & Opportunity Bank")
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: exportStatus)
    }

    private func flashExportStatus(_ message: String) {
        exportStatus = message
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(3000))
            if exportStatus == message {
                exportStatus = nil
            }
        }
    }

    private var opportunitiesTabBody: some View {
        let report = globalOpportunityReport
        let matches = filteredOpportunities

        return Group {
            if report.totalSignals == 0 {
                emptyState(
                    kicker: "NO OPPORTUNITIES YET",
                    title: "No opportunity signals extracted yet",
                    detail: "Click Scrape Top Comments inside any Research Dashboard to mine frustration, request, and competitor mention signals across Breakout & Top Videos."
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            Button("All (\(report.totalSignals))") {
                                withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                    selectedOpportunityCategory = nil
                                }
                            }
                            .buttonStyle(SwissOutlineButtonStyle(active: selectedOpportunityCategory == nil, compact: true))
                            ForEach(OpportunityCategory.allCases) { category in
                                Button("\(category.rawValue) (\(report.matches(for: category).count))") {
                                    withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                        selectedOpportunityCategory = (selectedOpportunityCategory == category) ? nil : category
                                    }
                                }
                                .buttonStyle(SwissOutlineButtonStyle(active: selectedOpportunityCategory == category, compact: true))
                            }
                        }

                        if !report.mentionRollup.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    SwissKicker("Competitor & Product Mentions Leaderboard")
                                    if selectedEntityFilter != nil {
                                        Button("Clear filter") {
                                            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                                selectedEntityFilter = nil
                                            }
                                        }
                                        .buttonStyle(SwissLinkButtonStyle())
                                        .font(SwissFont.microStrong)
                                        .foregroundStyle(SwissColor.accent)
                                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                                    }
                                }
                                .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: selectedEntityFilter)

                                SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                                    ForEach(report.mentionRollup.prefix(16)) { entity in
                                        let isSelected = selectedEntityFilter == entity.id
                                        let painTag = entity.frustrationCount > 0 ? " · \(entity.frustrationCount) pain" : ""
                                        let reqTag = entity.requestCount > 0 ? " · \(entity.requestCount) req" : ""
                                        Button("\(entity.displayName) · \(entity.mentionCount)\(painTag)\(reqTag)") {
                                            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                                selectedEntityFilter = isSelected ? nil : entity.id
                                            }
                                        }
                                        .buttonStyle(SwissOutlineButtonStyle(active: isSelected, compact: true))
                                    }
                                }
                            }
                        }

                        if matches.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                SwissKicker("NO MATCHES")
                                Text("No opportunity signals match the active filters")
                                    .font(SwissFont.bodyStrong)
                                    .foregroundStyle(SwissColor.ink)
                                Button("Reset filters") {
                                    withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                        selectedOpportunityCategory = nil
                                        selectedEntityFilter = nil
                                        searchText = ""
                                    }
                                }
                                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                            }
                            .padding(.vertical, 12)
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                        } else {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(matches.prefix(120)) { match in
                                    let barColor: Color = switch match.category {
                                    case .frustration: SwissColor.accent
                                    case .request: SwissColor.caution
                                    case .mention: SwissColor.positive
                                    }
                                    let isCopied = copiedCommentID == match.id

                                    HStack(alignment: .top, spacing: 12) {
                                        Rectangle()
                                            .fill(barColor)
                                            .frame(width: 2)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text("“\(match.commentText)”")
                                                .font(SwissFont.body)
                                                .foregroundStyle(SwissColor.ink)
                                                .textSelection(.enabled)
                                            SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                                                SwissTag(match.category.rawValue, tone: match.category == .frustration ? .accent : (match.category == .request ? .caution : .positive))
                                                SwissTag(match.matchedTrigger)
                                                if let topic = match.videoTopic, !topic.isEmpty {
                                                    SwissTag(topic, tone: .ink)
                                                }
                                                Text("on @\(match.videoHandle)")
                                                    .font(SwissFont.micro)
                                                    .foregroundStyle(SwissColor.inkSecondary)
                                                if let likes = match.likes, likes > 0 {
                                                    Text("\(SwissNumber.compact(likes)) likes")
                                                        .font(SwissFont.microTabular)
                                                        .foregroundStyle(SwissColor.inkTertiary)
                                                }
                                            }
                                        }
                                        Spacer()
                                        HStack(spacing: 6) {
                                            if let onSendToVideoCreator {
                                                Button("Teaser") {
                                                    let video = library.videos.first { $0.postKey == match.videoPostKey }
                                                    onSendToVideoCreator(
                                                        VideoCreatorSeed(
                                                            copy: match.commentText,
                                                            topic: match.videoTopic,
                                                            sourceVideoPath: video?.moviePath
                                                        )
                                                    )
                                                }
                                                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                            }
                                            if let video = library.videos.first(where: { $0.postKey == match.videoPostKey }) {
                                                Button("View") { onOpenVideo(video) }
                                                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                            }
                                            Button {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(match.commentText, forType: .string)
                                                let id = match.id
                                                withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                                    copiedCommentID = id
                                                }
                                                Task { @MainActor in
                                                    try? await Task.sleep(for: .milliseconds(1600))
                                                    if copiedCommentID == id {
                                                        withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                                            copiedCommentID = nil
                                                        }
                                                    }
                                                }
                                            } label: {
                                                Text(isCopied ? "Copied" : "Copy")
                                                    .frame(minWidth: 42)
                                                    .contentTransition(.opacity)
                                            }
                                            .buttonStyle(SwissOutlineButtonStyle(active: isCopied, compact: true))
                                        }
                                    }
                                    .padding(.vertical, 8)
                                    .swissRowHover()
                                    .fixedSize(horizontal: false, vertical: true)
                                    SwissHairline()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func emptyState(kicker: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SwissKicker(kicker)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(SwissColor.ink)
            Text(detail)
                .font(SwissFont.body)
                .foregroundStyle(SwissColor.inkSecondary)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
