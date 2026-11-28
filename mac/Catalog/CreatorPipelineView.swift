import SwiftUI

struct CreatorPipelineView: View {
    let library: Library
    let onOpenCreator: (String) -> Void
    let onUpdateOutreach: (String, CreatorOutreachStatus, String?) -> Void
    let onSetTracking: (CreatorHandle, Platform, Bool, Bool) async throws -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var statusFilter: CreatorOutreachStatus? = nil
    @State private var searchText = ""
    @State private var draftingCreator: Creator? = nil

    private var trackedCreators: [Creator] {
        library.creators.filter(\.isTracked)
    }

    private func bestRatio(for creator: Creator) -> (ratio: Double, views: Int, followers: Int)? {
        library.videos
            .filter { $0.creatorId == creator.id }
            .compactMap { v -> (ratio: Double, views: Int, followers: Int)? in
                guard let views = v.views,
                      let paw = library.punchAboveWeight(views: views, platform: v.platform, handle: v.handle) else {
                    return nil
                }
                return (paw.ratio, views, paw.followers)
            }
            .max { $0.ratio < $1.ratio }
    }

    private func creatorVideosCount(_ creator: Creator) -> Int {
        library.videos.filter { $0.creatorId == creator.id }.count
    }

    private func topFollowers(_ creator: Creator) -> Int? {
        creator.accounts.compactMap { account in
            library.followerCount(platform: account.platform, handle: account.handle)
        }.max()
    }

    private var filteredCreators: [Creator] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trackedCreators.filter { creator in
            if let statusFilter, creator.effectiveOutreach != statusFilter { return false }
            if q.isEmpty { return true }
            let inName = creator.displayName.lowercased().contains(q)
            let inHandle = creator.accounts.contains { $0.handle.canonical.contains(q) }
            let inNotes = creator.outreachNotes?.lowercased().contains(q) == true
            return inName || inHandle || inNotes
        }
        .sorted { lhs, rhs in
            let lRatio = bestRatio(for: lhs)?.ratio ?? -1
            let rRatio = bestRatio(for: rhs)?.ratio ?? -1
            if lRatio != rRatio { return lRatio > rRatio }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    var body: some View {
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
                    Button("All (\(trackedCreators.count))") {
                        withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                            statusFilter = nil
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: statusFilter == nil, compact: true))
                    ForEach(CreatorOutreachStatus.allCases) { status in
                        let count = trackedCreators.filter { $0.effectiveOutreach == status }.count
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

            if filteredCreators.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SwissKicker("EMPTY PIPELINE")
                    Text(trackedCreators.isEmpty ? "No tracked creators yet" : "No creators match this stage")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SwissColor.ink)
                    Text("Track standout creators from any Research Dashboard or Niche Explorer to manage UGC outreach here.")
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
                                value: "\(trackedCreators.count)",
                                detail: "Across TikTok & YouTube"
                            ),
                            SwissKPIItem(
                                label: "Active UGC",
                                value: "\(trackedCreators.filter { $0.effectiveOutreach == .active }.count)",
                                detail: "Live creator partners",
                                emphasize: trackedCreators.contains { $0.effectiveOutreach == .active }
                            ),
                            SwissKPIItem(
                                label: "In Conversation",
                                value: "\(trackedCreators.filter { $0.effectiveOutreach == .contacted || $0.effectiveOutreach == .negotiating }.count)",
                                detail: "Contacted or negotiating"
                            ),
                            SwissKPIItem(
                                label: "Prospects",
                                value: "\(trackedCreators.filter { $0.effectiveOutreach == .prospect }.count)",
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

                            ForEach(filteredCreators) { creator in
                                let ratio = bestRatio(for: creator)
                                let audience = topFollowers(creator)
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

                                    Text("\(creatorVideosCount(creator))")
                                        .font(SwissFont.tabular)
                                        .foregroundStyle(SwissColor.inkSecondary)
                                        .frame(width: 56, alignment: .trailing)

                                    Group {
                                        if let ratio {
                                            Text("\(ratio.ratio.formatted(.number.precision(.fractionLength(1))))×")
                                                .font(SwissFont.tabularStrong)
                                                .foregroundStyle(ratio.ratio >= Library.punchAboveWeightThreshold ? SwissColor.accent : SwissColor.ink)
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
                                                onUpdateOutreach(creator.id, newStage, creator.outreachNotes)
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
                                            draftingCreator = creator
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
        .sheet(item: $draftingCreator) { target in
            CreatorOutreachSheet(creator: target, library: library) { subject in
                let mergedNotes: String
                if let existing = target.outreachNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
                    mergedNotes = existing
                } else {
                    mergedNotes = "DM drafted: \(subject)"
                }
                onUpdateOutreach(target.id, .contacted, mergedNotes)
            }
        }
    }
}
