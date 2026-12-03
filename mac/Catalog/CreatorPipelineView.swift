import SwiftUI

struct CreatorPipelineSnapshot {
    struct Row: Identifiable {
        let creator: Creator
        let videoCount: Int
        let audience: Int?
        let bestReach: ViewsPerFollower?
        var id: String { creator.id }
    }

    let trackedCount: Int
    let matchingCount: Int
    let totals: [CreatorOutreachStatus: Int]
    let matchingStages: [CreatorOutreachStatus: Int]
    let rows: [Row]

    init(library: Library, search: String, stage: CreatorOutreachStatus?) {
        let tracked = library.creators.filter(\.isTracked)
        trackedCount = tracked.count
        totals = tracked.reduce(into: [:]) { $0[$1.effectiveOutreach, default: 0] += 1 }
        let query = AnalyticsCore.normalizedTerm(search)
        let handle = CreatorHandle(query)
        let matches = tracked.filter { creator in
            query.isEmpty || creator.displayName.lowercased().contains(query)
                || creator.outreachNotes?.lowercased().contains(query) == true
                || (!handle.isEmpty && creator.accounts.contains { $0.handle.canonical.contains(handle.canonical) })
        }
        matchingCount = matches.count
        matchingStages = matches.reduce(into: [:]) { $0[$1.effectiveOutreach, default: 0] += 1 }
        let visible = matches.filter { stage == nil || $0.effectiveOutreach == stage }
        guard !visible.isEmpty else {
            rows = []
            return
        }
        let posts = Dictionary(grouping: library.videos, by: \.creatorId)
        rows = visible.map { creator in
            let videos = posts[creator.id] ?? []
            let best = videos.lazy.compactMap {
                library.punchAboveWeight(views: $0.views, platform: $0.platform, handle: $0.handle)
            }.max()
            let audience = creator.accounts.compactMap {
                library.followerCount(platform: $0.platform, handle: $0.handle)
            }.max()
            return Row(creator: creator, videoCount: videos.count, audience: audience, bestReach: best)
        }.sorted { lhs, rhs in
            func byName() -> Bool {
                let order = lhs.creator.displayName.localizedCaseInsensitiveCompare(rhs.creator.displayName)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
            return AnalyticsCore.descending(lhs.bestReach, rhs.bestReach, tie: byName())
        }
    }
}

struct CreatorPipelineView: View {
    let library: Library
    let onOpenCreator: (String) -> Void
    let onChangeStage: (String, CreatorOutreachStatus) -> Void
    let onMarkContacted: (String, String) async throws -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var statusFilter: CreatorOutreachStatus? = nil
    @State private var searchText = ""
    @State private var draftingCreator: OutreachEvidence?

    var body: some View {
        let pipeline = CreatorPipelineSnapshot(library: library, search: searchText, stage: statusFilter)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        SwissKicker("UGC OUTREACH CRM")
                        Text("Creator Pipeline")
                            .font(SwissFont.displayTitle)
                            .tracking(-0.5)
                            .foregroundStyle(SwissColor.ink)
                    }
                    Spacer()
                    SwissSearchField(
                        placeholder: "Filter creators or notes…",
                        text: $searchText,
                        width: 230
                    )
                }

                SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    Button("All (\(pipeline.matchingCount))") {
                        withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                            statusFilter = nil
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: statusFilter == nil, compact: true))
                    ForEach(CreatorOutreachStatus.allCases) { status in
                        let count = pipeline.matchingStages[status, default: 0]
                        Button("\(status.label) (\(count))") {
                            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                statusFilter = (statusFilter == status) ? nil : status
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(active: statusFilter == status, compact: true))
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 14)
            .background(SwissColor.surface)

            SwissHairline()

            if pipeline.rows.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SwissKicker("EMPTY PIPELINE")
                    Text(pipeline.trackedCount == 0 ? "No tracked creators yet" : "No matching creators")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SwissColor.ink)
                    Text(pipeline.trackedCount == 0 ? "Track a creator from a Research Dashboard or Niche Explorer." : "Change the search or select a different stage.")
                        .font(SwissFont.body)
                        .foregroundStyle(SwissColor.inkSecondary)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        SwissKPIStrip(items: [
                            SwissKPIItem(
                                label: "Tracked Creators",
                                value: "\(pipeline.trackedCount)",
                                detail: "Across TikTok & YouTube"
                            ),
                            SwissKPIItem(
                                label: "Active UGC",
                                value: "\(pipeline.totals[.active, default: 0])",
                                detail: "Live creator partners",
                                emphasize: pipeline.totals[.active, default: 0] > 0
                            ),
                            SwissKPIItem(
                                label: "In Conversation",
                                value: "\(pipeline.totals[.contacted, default: 0] + pipeline.totals[.negotiating, default: 0])",
                                detail: "Contacted or negotiating"
                            ),
                            SwissKPIItem(
                                label: "Prospects",
                                value: "\(pipeline.totals[.prospect, default: 0])",
                                detail: "Ready for outreach"
                            ),
                        ])

                        VStack(spacing: 0) {
                            SwissTableHeaderRow {
                                Text("CREATOR / ACCOUNTS").frame(maxWidth: .infinity, alignment: .leading)
                                Text("AUDIENCE").frame(width: 78, alignment: .trailing)
                                Text("VIDEOS").frame(width: 56, alignment: .trailing)
                                Text("BEST V÷FOL").frame(width: 78, alignment: .trailing)
                                Text("STAGE").frame(width: 132, alignment: .leading)
                                Text("NOTES").frame(width: 170, alignment: .leading)
                                Text("").frame(width: 142, alignment: .trailing)
                            }

                            ForEach(pipeline.rows) { row in
                                let creator = row.creator
                                let audience = row.audience
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Button {
                                            onOpenCreator(creator.id)
                                        } label: {
                                            Text(creator.displayName)
                                                .font(SwissFont.bodyStrong)
                                                .foregroundStyle(SwissColor.ink)
                                                .lineLimit(1)
                                        }
                                        .buttonStyle(SwissLinkButtonStyle())
                                        Text(creator.accounts.map { "\($0.platformLabel) @\($0.handle)" }.joined(separator: " · "))
                                            .font(SwissFont.micro)
                                            .foregroundStyle(SwissColor.inkSecondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(audience.map { SwissNumber.compact($0) } ?? "—")
                                        .font(SwissFont.tabular)
                                        .foregroundStyle(audience != nil ? SwissColor.ink : SwissColor.inkTertiary)
                                        .frame(width: 78, alignment: .trailing)

                                    Text("\(row.videoCount)")
                                        .font(SwissFont.tabular)
                                        .foregroundStyle(SwissColor.inkSecondary)
                                        .frame(width: 56, alignment: .trailing)

                                    Group {
                                        if let reach = row.bestReach {
                                            Text("\(reach.ratio.formatted(.number.precision(.fractionLength(1))))×")
                                                .font(SwissFont.tabularStrong)
                                                .foregroundStyle(reach.qualifies ? SwissColor.accent : SwissColor.ink)
                                        } else {
                                            Text("—")
                                                .font(SwissFont.tabular)
                                                .foregroundStyle(SwissColor.inkTertiary)
                                        }
                                    }
                                    .frame(width: 78, alignment: .trailing)

                                    Picker("Stage", selection: Binding(
                                        get: { creator.effectiveOutreach },
                                        set: { newStage in
                                            if newStage != creator.effectiveOutreach {
                                                onChangeStage(creator.id, newStage)
                                            }
                                        }
                                    )) {
                                        ForEach(CreatorOutreachStatus.allCases) { Text($0.label).tag($0) }
                                    }
                                    .labelsHidden()
                                    .controlSize(.small)
                                    .frame(width: 132)

                                    let cleanNotes = creator.outreachNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
                                    Text(cleanNotes?.isEmpty == false ? (cleanNotes ?? "—") : "—")
                                        .font(SwissFont.micro)
                                        .foregroundStyle(cleanNotes?.isEmpty == false ? SwissColor.inkSecondary : SwissColor.inkTertiary)
                                        .lineLimit(1)
                                        .frame(width: 170, alignment: .leading)

                                    HStack(spacing: 6) {
                                        Button("Draft DM") {
                                            draftingCreator = OutreachEvidence(creator: creator, library: library)
                                        }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                        Button("Open") {
                                            onOpenCreator(creator.id)
                                        }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                    }
                                    .frame(width: 142, alignment: .trailing)
                                }
                                .padding(.vertical, 10)
                                .swissRowHover()
                                SwissHairline()
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(SwissColor.canvas)
        .navigationTitle("Creator Pipeline")
        .sheet(item: $draftingCreator) { evidence in
            CreatorOutreachSheet(evidence: evidence) { subject in
                try await onMarkContacted(evidence.creatorID, subject)
            }
        }
    }
}
