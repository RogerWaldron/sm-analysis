import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum HookBankTab: String, CaseIterable, Identifiable {
    case hooks = "Deconstructed Hooks"
    case opportunities = "Opportunities"
    case voc = "Voice of Customer"

    var id: String { rawValue }
}

struct HookBankOpportunities {
    let topics: [String]
    let topic: String?
    let report: OpportunityAnalysisReport
    let entity: String?
    let entityChoices: [MentionEntityRollup]
    let categoryCounts: [OpportunityCategory: Int]
    let allCount: Int
    let matches: [OpportunityCommentMatch]

    init(library: Library, selectedTopic: String?, selectedEntity: String?, category: OpportunityCategory?, search: String) {
        let choices = library.videos.searchTermChoices
        topics = choices
        topic = selectedTopic.flatMap { selected in
            let key = AnalyticsCore.normalizedTerm(selected)
            return choices.first { AnalyticsCore.normalizedTerm($0) == key }
        }
        report = CommentOpportunityAnalyzer.analyze(videos: library.researchVideos(for: topic),
            customKeywords: library.opportunityKeywords, selectedTopic: topic)
        let selected = report.mentionRollup.first { $0.id == selectedEntity }
        entity = selected?.id
        var leaders = Array(report.mentionRollup.prefix(16))
        if let selected, !leaders.contains(where: { $0.id == selected.id }) { leaders.append(selected) }
        entityChoices = leaders
        let filtered = report.filteredMatches(category: nil, entity: entity, search: search)
        allCount = filtered.count
        categoryCounts = filtered.reduce(into: [:]) { $0[$1.category, default: 0] += 1 }
        matches = category.map { selected in filtered.filter { $0.category == selected } } ?? filtered
    }
}

struct HookBankFeedback<Value> {
    private(set) var value: Value?
    private(set) var id: UUID?

    mutating func show(_ value: Value) {
        self.value = value
        id = UUID()
    }

    mutating func expire(_ receipt: UUID) {
        if id == receipt {
            value = nil
            id = nil
        }
    }
}

enum HookBankCopyTarget: Equatable {
    case comment(PostKey, String)
    case opportunity(String)
}

enum HookBankCopyResult: Equatable {
    case copied(HookBankCopyTarget)
    case failed(HookBankCopyTarget)

    init(text: String, target: HookBankCopyTarget, write: (String) -> Bool) {
        self = write(text) ? .copied(target) : .failed(target)
    }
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
    @State private var copyFeedback = HookBankFeedback<HookBankCopyResult>()
    @State private var exportFeedback = HookBankFeedback<String>()

    private var hookVideos: [Video] {
        library.videos.filter {
            $0.hookType != nil || $0.parsedDeconstruction != nil || $0.ctaText != nil || $0.brand != nil
        }
    }

    private var allHookTypes: [String] {
        let types = hookVideos.compactMap { $0.hookType ?? $0.parsedDeconstruction?.hookType }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(Set(types)).sorted()
    }

    private func filteredHookVideos(for topic: String?) -> [Video] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hookVideos.filter { v in
            if let topic, !v.hasSearchTerm(topic) { return false }
            let hType = v.hookType ?? v.parsedDeconstruction?.hookType
            if let selectedHookType, hType?.caseInsensitiveCompare(selectedHookType) != .orderedSame { return false }
            if q.isEmpty { return true }
            let haystack = [
                v.name, v.handle.display, v.brand ?? "", hType ?? "", v.ctaText ?? "",
                v.parsedDeconstruction?.hookSummary ?? "",
                v.parsedDeconstruction?.marketingAngle ?? "",
                v.parsedDeconstruction?.onScreenHookText.joined(separator: " ") ?? "",
            ].joined(separator: " ").lowercased()
            return haystack.contains(q)
        }
        .sorted { ($0.views ?? -1) > ($1.views ?? -1) }
    }

    private func filteredComments(for topic: String?) -> [(video: Video, comment: SavedComment)] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results: [(video: Video, comment: SavedComment)] = []
        for video in library.researchVideos(for: topic) {
            for comment in video.usableComments {
                if !q.isEmpty && !comment.text.lowercased().contains(q) && !video.handle.display.lowercased().contains(q) {
                    continue
                }
                results.append((video: video, comment: comment))
            }
        }
        return results.sorted { ($0.comment.likes ?? -1) > ($1.comment.likes ?? -1) }
    }

    var body: some View {
        let opportunities = HookBankOpportunities(library: library, selectedTopic: selectedTopic,
            selectedEntity: selectedEntityFilter, category: selectedOpportunityCategory, search: searchText)
        let report = opportunities.report
        let hooks = filteredHookVideos(for: opportunities.topic)
        let comments = filteredComments(for: opportunities.topic)
        return VStack(alignment: .leading, spacing: 0) {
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
                    if activeTab == .opportunities && report.totalSignals > 0 {
                        HStack(spacing: 6) {
                            Button("Export topic CSV") {
                                if let name = ResearchExporter.saveText(
                                    { ResearchExporter.opportunityReportCSV(report) },
                                    defaultFilename: "opportunities.csv", fileType: .commaSeparatedText
                                ) {
                                    exportFeedback.show("Exported \(name).")
                                }
                            }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))

                            Button("Export topic Markdown") {
                                let label = opportunities.topic ?? "All Niches"
                                if let name = ResearchExporter.saveText(
                                    { ResearchExporter.opportunityReportMarkdown(report, scopeLabel: label) },
                                    defaultFilename: "opportunities.md", fileType: .plainText
                                ) {
                                    exportFeedback.show("Exported \(name).")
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
                            SwissUnderlineTabItem(HookBankTab.hooks, label: "Deconstructed Hooks", count: hooks.count),
                            SwissUnderlineTabItem(HookBankTab.opportunities, label: "Opportunities", count: opportunities.matches.count),
                            SwissUnderlineTabItem(HookBankTab.voc, label: "Voice of Customer", count: comments.count),
                        ],
                        selection: $activeTab
                    )
                    Spacer()
                    if let exportStatus = exportFeedback.value {
                        Text(exportStatus)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.positive)
                            .padding(.bottom, 5)
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                    HStack(spacing: 8) {
                        if !opportunities.topics.isEmpty {
                            Picker("Topic", selection: Binding(get: { opportunities.topic }, set: { selectedTopic = $0 })) {
                                Text("All topics").tag(String?.none)
                                ForEach(opportunities.topics, id: \.self) { Text($0).tag(Optional($0)) }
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
                if hooks.isEmpty {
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

                            ForEach(hooks) { video in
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
                opportunitiesTabBody(opportunities)
            } else {
                if comments.isEmpty {
                    emptyState(
                        kicker: "NO COMMENTS YET",
                        title: "No mined comments yet",
                        detail: "Use Mine VoC in the Ad Inspector to collect buyer objections and verbatim hook phrases."
                    )
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(comments.prefix(100).enumerated()), id: \.offset) { _, entry in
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
                                    copyButton(entry.comment.text, target: .comment(entry.video.postKey, entry.comment.id))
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
        .onChange(of: opportunities.topic, initial: true) { _, topic in selectedTopic = topic }
        .onChange(of: opportunities.entity, initial: true) { _, entity in selectedEntityFilter = entity }
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: exportFeedback.id)
        .task(id: exportFeedback.id) { [receipt = exportFeedback.id] in
            guard let receipt else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            exportFeedback.expire(receipt)
        }
        .task(id: copyFeedback.id) { [receipt = copyFeedback.id] in
            guard let receipt else { return }
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                copyFeedback.expire(receipt)
            }
        }
    }

    private func copyButton(_ text: String, target: HookBankCopyTarget) -> some View {
        let copied = copyFeedback.value == .copied(target)
        let failed = copyFeedback.value == .failed(target)
        return Button {
            let result = HookBankCopyResult(text: text, target: target) {
                NSPasteboard.general.clearContents()
                return NSPasteboard.general.setString($0, forType: .string)
            }
            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                copyFeedback.show(result)
            }
        } label: {
            Text(copied ? "Copied" : failed ? "Retry copy" : "Copy")
                .frame(minWidth: 42)
                .contentTransition(.opacity)
        }
        .buttonStyle(SwissOutlineButtonStyle(active: copied, compact: true))
    }

    private func opportunitiesTabBody(_ opportunities: HookBankOpportunities) -> some View {
        let report = opportunities.report
        let matches = opportunities.matches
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
                            Button("All (\(opportunities.allCount))") {
                                withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                    selectedOpportunityCategory = nil
                                }
                            }
                            .buttonStyle(SwissOutlineButtonStyle(active: selectedOpportunityCategory == nil, compact: true))
                            ForEach(OpportunityCategory.allCases) { category in
                                Button("\(category.rawValue) (\(opportunities.categoryCounts[category, default: 0]))") {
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
                                    if opportunities.entity != nil {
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
                                    ForEach(opportunities.entityChoices) { entity in
                                        let isSelected = opportunities.entity == entity.id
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
                                            copyButton(match.commentText, target: .opportunity(match.id))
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
