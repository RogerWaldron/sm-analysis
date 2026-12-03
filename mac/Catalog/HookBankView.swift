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
    let results: OpportunityResults
    let hasCommentsElsewhere: Bool

    var emptyDetail: String? {
        guard report.totalSignals == 0 else { return nil }
        let scope = topic == nil ? "the library" : "this topic"
        if report.processedCommentCount > 0 {
            return "No processed comments in \(scope) matched a frustration, request or mention. Review the quotes or adjust opportunity keywords."
        }
        if report.totalRawComments > 0 {
            return "The saved comments in \(scope) were too short, emoji only or internal identifiers. Collect more comments from the Research Dashboard."
        }
        if hasCommentsElsewhere {
            return "This topic has no saved comments. Choose another topic or All topics to see results from other comments."
        }
        return "Use Scrape Top Comments in the Research Dashboard to collect comments for analysis."
    }

    init(library: Library, selectedTopic: String?, selectedEntity: String?, category: OpportunityCategory?, search: String) {
        let choices = library.videos.searchTermChoices
        topics = choices
        topic = selectedTopic.flatMap { selected in
            let key = AnalyticsCore.normalizedTerm(selected)
            return choices.first { AnalyticsCore.normalizedTerm($0) == key }
        }
        report = CommentOpportunityAnalyzer.analyze(videos: library.researchVideos(for: topic),
            customKeywords: library.opportunityKeywords, selectedTopic: topic)
        hasCommentsElsewhere = report.totalRawComments == 0 && topic != nil
            && library.videos.contains { $0.savedComments?.isEmpty == false }
        results = OpportunityResults(report: report, selectedEntity: selectedEntity, choiceLimit: 16, category: category, search: search)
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

struct HookBankCopyResult: Equatable {
    private let target: HookBankCopyTarget
    private let text: String
    private let copied: Bool

    init(text: String, target: HookBankCopyTarget, write: (String) -> Bool) {
        self.target = target
        self.text = text
        copied = write(text)
    }

    func acknowledgement(for target: HookBankCopyTarget, text: String) -> Bool? {
        guard self.target == target, self.text.utf8.elementsEqual(text.utf8) else { return nil }
        return copied
    }
}

struct EvidenceCopyButton: View {
    let text: String
    let target: HookBankCopyTarget
    @Binding var feedback: HookBankFeedback<HookBankCopyResult>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let copied = feedback.value?.acknowledgement(for: target, text: text)
        Button {
            let result = HookBankCopyResult(text: text, target: target) {
                NSPasteboard.general.clearContents()
                return NSPasteboard.general.setString($0, forType: .string)
            }
            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                feedback.show(result)
            }
        } label: {
            Text(copied == true ? "Copied" : copied == false ? "Retry copy" : "Copy")
                .frame(minWidth: 42)
                .contentTransition(.opacity)
        }
        .buttonStyle(SwissOutlineButtonStyle(active: copied == true, compact: true))
    }
}

extension View {
    func expireCopyFeedback(_ feedback: Binding<HookBankFeedback<HookBankCopyResult>>) -> some View {
        let receipt = feedback.wrappedValue.id
        return task(id: receipt) { @MainActor in
            guard let receipt else { return }
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            feedback.wrappedValue.expire(receipt)
        }
    }
}

struct OpportunityPreview {
    let matches: [OpportunityCommentMatch]
    let limit: Int

    func visible(expanded: Bool) -> ArraySlice<OpportunityCommentMatch> {
        expanded ? matches[...] : matches.prefix(max(0, limit))
    }
}

struct OpportunityRows<Row: View>: View {
    let preview: OpportunityPreview
    @ViewBuilder let row: (OpportunityCommentMatch) -> Row
    @State private var expanded = false

    var body: some View {
        let visible = preview.visible(expanded: expanded)
        LazyVStack(alignment: .leading, spacing: 0) {
            if preview.matches.count > preview.limit {
                Button(expanded ? "Show fewer" : "Showing \(visible.count) of \(preview.matches.count) · Show all") {
                    expanded.toggle()
                }
                .buttonStyle(SwissLinkButtonStyle())
                .padding(.vertical, 6)
            }
            ForEach(visible, content: row)
        }
    }
}

struct OpportunitySources {
    private let videos: [PostKey: Video]

    init(_ rows: [Video]) {
        videos = Dictionary(rows.lazy.map { ($0.postKey, $0) }, uniquingKeysWith: { first, _ in first })
    }

    subscript(key: PostKey) -> Video? { videos[key] }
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

    var body: some View {
        let opportunities = HookBankOpportunities(library: library, selectedTopic: selectedTopic,
            selectedEntity: selectedEntityFilter, category: selectedOpportunityCategory, search: searchText)
        let report = opportunities.report
        let rows = HookBankRows(library: library, topic: opportunities.topic, selectedHookType: selectedHookType, search: searchText)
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
                            SwissUnderlineTabItem(HookBankTab.hooks, label: "Deconstructed Hooks", count: rows.hooks.count),
                            SwissUnderlineTabItem(HookBankTab.opportunities, label: "Opportunities", count: opportunities.results.matches.count),
                            SwissUnderlineTabItem(HookBankTab.voc, label: "Voice of Customer", count: rows.quotes.count),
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
                        if activeTab == .hooks && !rows.hookTypes.isEmpty {
                            Picker("Hook Type", selection: Binding(get: { rows.hookType }, set: { selectedHookType = $0 })) {
                                Text("All hook types").tag(String?.none)
                                ForEach(rows.hookTypes, id: \.self) { Text($0).tag(Optional($0)) }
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
                if rows.hooksHiddenByFilters {
                    emptyState(kicker: "NO MATCHES", title: "No hooks match the active filters",
                               detail: "Change the topic, hook type or search to see more hooks.")
                } else if rows.hooks.isEmpty {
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

                            ForEach(rows.hooks) { hook in
                                let video = hook.video

                                HStack(alignment: .top, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(hook.headline)
                                            .font(SwissFont.bodyStrong)
                                            .foregroundStyle(SwissColor.ink)
                                        HStack(spacing: 6) {
                                            Text("@\(video.handle)")
                                                .font(SwissFont.micro)
                                                .foregroundStyle(SwissColor.inkSecondary)
                                            if let brand = hook.brand {
                                                SwissTag(brand, tone: .ink)
                                            }
                                            if let topic = hook.topic {
                                                SwissTag(topic)
                                            }
                                        }
                                        if let ocr = hook.openingText, !ocr.isEmpty {
                                            Text("0–3s OCR: \(ocr)")
                                                .font(SwissFont.micro)
                                                .foregroundStyle(SwissColor.inkSecondary)
                                        }
                                        if let angle = hook.angle {
                                            Text(angle)
                                                .font(SwissFont.micro)
                                                .foregroundStyle(SwissColor.inkSecondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 4) {
                                        if let hookLabel = hook.type {
                                            SwissTag(hookLabel, tone: .accent)
                                        }
                                        if let fmt = hook.format {
                                            Text(fmt).font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary)
                                        }
                                    }
                                    .frame(width: 165, alignment: .leading)

                                    Text(hook.cta ?? "—")
                                        .font(SwissFont.micro)
                                        .foregroundStyle(hook.cta != nil ? SwissColor.ink : SwissColor.inkTertiary)
                                        .lineLimit(2)
                                        .frame(width: 160, alignment: .leading)

                                    Text(video.views.map { SwissNumber.compact($0) } ?? "—")
                                        .font(SwissFont.tabularStrong)
                                        .foregroundStyle(SwissColor.ink)
                                        .frame(width: 68, alignment: .trailing)

                                    HStack(spacing: 6) {
                                        if let onSendToVideoCreator {
                                            Button("Teaser") {
                                                if let seed = hook.teaserSeed { onSendToVideoCreator(seed) }
                                            }
                                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                            .disabled(hook.teaserCopy == nil)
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
                if rows.quotesHiddenByFilters {
                    emptyState(kicker: "NO MATCHES", title: "No customer quotes match the active filters",
                               detail: "Change the topic or search to see more quotes.")
                } else if rows.quotes.isEmpty && report.totalRawComments > 0 {
                    emptyState(kicker: "NO USABLE QUOTES", title: "No saved comments passed the quote filter",
                               detail: "Short comments, emoji-only comments and internal identifiers are excluded.")
                } else if rows.quotes.isEmpty {
                    emptyState(
                        kicker: "NO COMMENTS YET",
                        title: "No mined comments yet",
                        detail: "Use Mine VoC in the Ad Inspector to collect buyer objections and verbatim hook phrases."
                    )
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if rows.quotes.count > rows.visibleQuotes.count {
                                Text("Showing the top \(rows.visibleQuotes.count) of \(rows.quotes.count) quotes. Search to narrow the list.")
                                    .font(SwissFont.micro)
                                    .foregroundStyle(SwissColor.inkSecondary)
                            }
                            ForEach(rows.visibleQuotes) { entry in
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
                                            if let topic = entry.topic {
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
                                            onSendToVideoCreator(entry.teaserSeed)
                                        }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                    }
                                    EvidenceCopyButton(text: entry.comment.text, target: .comment(entry.video.postKey, entry.comment.id), feedback: $copyFeedback)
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
        .expireCopyFeedback($copyFeedback)
        .onChange(of: opportunities.topic, initial: true) { _, topic in selectedTopic = topic }
        .onChange(of: rows.hookType, initial: true) { _, type in selectedHookType = type }
        .onChange(of: opportunities.results.entity, initial: true) { _, entity in selectedEntityFilter = entity }
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: exportFeedback.id)
        .task(id: exportFeedback.id) { [receipt = exportFeedback.id] in
            guard let receipt else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            exportFeedback.expire(receipt)
        }
    }

    private func opportunitiesTabBody(_ opportunities: HookBankOpportunities) -> some View {
        let report = opportunities.report
        let matches = opportunities.results.matches
        return Group {
            if let detail = opportunities.emptyDetail {
                emptyState(kicker: "NO OPPORTUNITIES", title: "No opportunity signals in this selection", detail: detail)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            Button("All (\(opportunities.results.allCount))") {
                                withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                    selectedOpportunityCategory = nil
                                }
                            }
                            .buttonStyle(SwissOutlineButtonStyle(active: selectedOpportunityCategory == nil, compact: true))
                            ForEach(OpportunityCategory.allCases) { category in
                                Button("\(category.rawValue) (\(opportunities.results.categoryCounts[category, default: 0]))") {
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
                                    if opportunities.results.entity != nil {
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
                                    ForEach(opportunities.results.entityChoices) { entity in
                                        let isSelected = opportunities.results.entity == entity.id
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
                            let sources = OpportunitySources(library.videos)
                            OpportunityRows(preview: .init(matches: matches, limit: 120)) { match in
                                let video = sources[match.videoPostKey]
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
                                        if let video {
                                            Button("View") { onOpenVideo(video) }
                                                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                        }
                                        EvidenceCopyButton(text: match.commentText, target: .opportunity(match.id), feedback: $copyFeedback)
                                    }
                                }
                                .padding(.vertical, 8)
                                .swissRowHover()
                                .fixedSize(horizontal: false, vertical: true)
                                SwissHairline()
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
