import SwiftUI

struct CreatorCRMHeader: View {
    let creator: Creator
    let videos: [Video]
    @Binding var notesDraft: String
    let onUpdateOutreach: (CreatorOutreachStatus, String) -> Void
    let onLinkPlatform: () -> Void
    let onSetTracking: (Bool, Bool) -> Void
    var onDraftDM: (() -> Void)? = nil

    @State private var selectedStatus: CreatorOutreachStatus = .prospect

    private func platformStats(for platform: Platform) -> (count: Int, medianViews: Int?, medianLikeRate: Double?) {
        let slice = videos.filter { $0.platform == platform }
        let views = slice.compactMap(\.views).sorted()
        let rates = slice.compactMap(\.likeRate).sorted()
        return (
            slice.count,
            views.isEmpty ? nil : views[views.count / 2],
            rates.isEmpty ? nil : rates[rates.count / 2]
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissHairline()
            HStack(spacing: 10) {
                ForEach(creator.accounts) { account in
                    let stats = platformStats(for: account.platform)
                    let viewsText = stats.medianViews.map { " · med \(SwissNumber.compact($0))" } ?? ""
                    let rateText = stats.medianLikeRate.map { " · \((($0) * 100).formatted(.number.precision(.fractionLength(1))))%" } ?? ""
                    HStack(spacing: 6) {
                        Text(account.platformLabel.uppercased())
                            .font(SwissFont.kicker)
                            .foregroundStyle(SwissColor.inkTertiary)
                        Text("@\(account.handle)")
                            .font(SwissFont.microStrong)
                            .foregroundStyle(SwissColor.ink)
                        Text("\(stats.count) posts\(viewsText)\(rateText)")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                }

                CreatorTrackingMenu(
                    tracksContent: creator.tracksContent,
                    tracksAds: creator.tracksAds,
                    onChange: onSetTracking
                )

                let creatorTopics = videos.compactMap(\.topic).uniqued()
                SessionAssignmentMenu(
                    platform: .tiktok,
                    target: .creator(id: creator.id, topics: creatorTopics)
                )
                SessionAssignmentMenu(
                    platform: .youtube,
                    target: .creator(id: creator.id, topics: creatorTopics)
                )

                Button("Link Account", action: onLinkPlatform)
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))

                if let onDraftDM {
                    Button("Draft DM", action: onDraftDM)
                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                        .help("Generate a personalized UGC outreach DM using this creator's standout video and hook style")
                }

                Spacer()
            }

            HStack(spacing: 10) {
                SwissKicker("Outreach")
                Picker("Outreach", selection: $selectedStatus) {
                    ForEach(CreatorOutreachStatus.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 145)
                .onChange(of: selectedStatus) { _, newStatus in
                    if newStatus != creator.effectiveOutreach {
                        onUpdateOutreach(newStatus, notesDraft)
                    }
                }

                SwissTextField(
                    placeholder: "UGC outreach notes, rates, email…",
                    text: $notesDraft,
                    font: SwissFont.micro,
                    onSubmit: { onUpdateOutreach(selectedStatus, notesDraft) }
                )
                .frame(maxWidth: 340)

                Button("Save CRM") {
                    onUpdateOutreach(selectedStatus, notesDraft)
                }
                .buttonStyle(SwissPrimaryButtonStyle(compact: true))

                Spacer()
            }
        }
        .onAppear { selectedStatus = creator.effectiveOutreach }
        .onChange(of: creator.id) { _, _ in selectedStatus = creator.effectiveOutreach }
    }
}

struct CreatorTrackingMenu: View {
    @State private var isHovered = false
    let tracksContent: Bool
    let tracksAds: Bool
    let onChange: (Bool, Bool) -> Void

    private var isTracked: Bool { tracksContent || tracksAds }

    private var buttonLabel: String {
        switch (tracksContent, tracksAds) {
        case (true, true): "Content + Ads"
        case (true, false): "Content"
        case (false, true): "Ads"
        case (false, false): "Track"
        }
    }

    var body: some View {
        Menu {
            Button {
                onChange(!tracksContent, tracksAds)
            } label: {
                Label("Track Content", systemImage: tracksContent ? "checkmark.circle.fill" : "circle")
            }

            Button {
                onChange(tracksContent, !tracksAds)
            } label: {
                Label("Track Ads", systemImage: tracksAds ? "checkmark.circle.fill" : "circle")
            }

            if !(tracksContent && tracksAds) {
                Button {
                    onChange(true, true)
                } label: {
                    Label("Track Content + Ads", systemImage: "checkmark.circle.fill")
                }
            }

            if isTracked {
                Divider()
                Button(role: .destructive) {
                    onChange(false, false)
                } label: {
                    Label("Stop tracking", systemImage: "xmark.circle")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Rectangle()
                    .fill(isTracked ? SwissColor.positive : SwissColor.inkTertiary)
                    .frame(width: 5, height: 5)
                Text(buttonLabel)
                    .font(.system(size: 11, weight: isTracked ? .semibold : .medium))
                    .foregroundStyle(isTracked ? SwissColor.ink : SwissColor.inkSecondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                isTracked ? SwissColor.surfaceMuted : (isHovered ? SwissColor.surfaceMuted.opacity(0.65) : Color.clear),
                in: Rectangle()
            )
            .overlay {
                Rectangle().strokeBorder(
                    isTracked
                        ? SwissColor.ink.opacity(isHovered ? 0.65 : 0.35)
                        : (isHovered ? SwissColor.ink.opacity(0.45) : SwissColor.hairline),
                    lineWidth: 1
                )
            }
            .animation(SwissMotion.hover, value: isHovered)
            .onHover { isHovered = $0 }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}
