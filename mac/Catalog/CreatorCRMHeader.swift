import SwiftUI

struct CreatorCRMHeader: View {
    let creator: Creator
    let videos: [Video]
    @Binding var notesDraft: String
    let onUpdateOutreach: (CreatorOutreachStatus, String) -> Void
    let onLinkPlatform: () -> Void
    let onSetTracking: (Bool, Bool) -> Void

    @State private var selectedStatus: CreatorOutreachStatus = .prospect

    private func platformStats(for platform: String) -> (count: Int, medianViews: Int?, medianLikeRate: Double?) {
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ForEach(creator.accounts) { account in
                    let stats = platformStats(for: account.platform)
                    let viewsText = stats.medianViews.map { " · med \($0.formatted(.number.notation(.compactName))) views" } ?? ""
                    let rateText = stats.medianLikeRate.map { " · \((($0) * 100).formatted(.number.precision(.fractionLength(1))))% like rate" } ?? ""
                    HStack(spacing: 6) {
                        Text("\(account.platformLabel) @\(account.handle)")
                            .font(.caption.weight(.semibold))
                        Text("(\(stats.count) posts\(viewsText)\(rateText))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.background.secondary, in: Capsule())
                }
                CreatorTrackingMenu(
                    tracksContent: creator.tracksContent,
                    tracksAds: creator.tracksAds,
                    onChange: onSetTracking
                )
                Button("Link platform account", systemImage: "link.badge.plus", action: onLinkPlatform)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
            }

            HStack(spacing: 10) {
                Text("Outreach").font(.caption).foregroundStyle(.secondary)
                Picker("Outreach", selection: $selectedStatus) {
                    ForEach(CreatorOutreachStatus.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 145)
                .onChange(of: selectedStatus) { _, newStatus in
                    if newStatus != creator.effectiveOutreach {
                        onUpdateOutreach(newStatus, notesDraft)
                    }
                }

                TextField("UGC outreach notes, rates, email…", text: $notesDraft)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(maxWidth: 320)

                Button("Save CRM") {
                    onUpdateOutreach(selectedStatus, notesDraft)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .onAppear { selectedStatus = creator.effectiveOutreach }
        .onChange(of: creator.id) { _, _ in selectedStatus = creator.effectiveOutreach }
    }
}

struct CreatorTrackingMenu: View {
    let tracksContent: Bool
    let tracksAds: Bool
    let onChange: (Bool, Bool) -> Void

    private var isTracked: Bool { tracksContent || tracksAds }

    private var buttonLabel: String {
        switch (tracksContent, tracksAds) {
        case (true, true): "Tracking: Content + Ads"
        case (true, false): "Tracking: Content"
        case (false, true): "Tracking: Ads"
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
                    Label("Track Content + Ads", systemImage: "sparkles")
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
            Label(buttonLabel, systemImage: isTracked ? "checkmark.circle.fill" : "plus.circle")
                .font(.caption.weight(.medium))
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
        .tint(isTracked ? .green : .accentColor)
    }
}
