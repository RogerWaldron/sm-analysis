import SwiftUI

struct CreatorNotesDraft {
    private(set) var edit: String?

    func text(saved: String?) -> String { edit ?? saved ?? "" }

    mutating func change(_ value: String, saved: String?) {
        edit = value.utf8.elementsEqual((saved ?? "").utf8) ? nil : value
    }

    func pendingWrite(saved: String?) -> String? {
        guard let value = edit?.trimmingUnicodeWhitespace,
              !value.utf8.elementsEqual((saved ?? "").utf8) else { return nil }
        return value
    }

    mutating func submit(saved: String?, write: (CreatorOutreachEdit) -> Void) {
        if let value = pendingWrite(saved: saved) { write(.notes(value)) }
        else { edit = nil }
    }

    mutating func reconcile(saved: String?, previous: Data? = nil) {
        guard let value = edit?.trimmingUnicodeWhitespace else { return }
        if value.utf8.elementsEqual((saved ?? "").utf8) || previous?.elementsEqual(value.utf8) == true {
            edit = nil
        }
    }
}

struct CreatorAccountStats {
    let count: Int
    let medianViews: Double?
    let medianLikeRate: Double?

    init(videos: [Video]) {
        count = videos.count
        medianViews = AnalyticsCore.median(videos.compactMap(\.views))
        medianLikeRate = AnalyticsCore.median(videos.compactMap(\.likeRate), includingZero: true)
    }

    static func byAccount(_ videos: [Video]) -> [AccountKey: CreatorAccountStats] {
        Dictionary(grouping: videos, by: \.accountKey).mapValues(Self.init(videos:))
    }
}

struct CreatorCRMHeader: View {
    let creator: Creator
    let videos: [Video]
    let onUpdateOutreach: (CreatorOutreachEdit) -> Void
    let onLinkPlatform: () -> Void
    let onSetTracking: (CreatorTrackingEdit) -> Void
    var onDraftDM: (() -> Void)? = nil

    @State private var notes = CreatorNotesDraft()

    private func saveNotes() {
        notes.submit(saved: creator.outreachNotes, write: onUpdateOutreach)
    }

    var body: some View {
        let statsByAccount = CreatorAccountStats.byAccount(videos)
        VStack(alignment: .leading, spacing: 10) {
            SwissHairline()
            HStack(spacing: 10) {
                ForEach(creator.accounts) { account in
                    let stats = statsByAccount[account.accountKey] ?? CreatorAccountStats(videos: [])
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
                Picker("Outreach", selection: Binding(get: { creator.effectiveOutreach }, set: { stage in
                    if stage != creator.effectiveOutreach { onUpdateOutreach(.stage(stage)) }
                })) {
                    ForEach(CreatorOutreachStatus.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 145)

                SwissTextField(
                    placeholder: "UGC outreach notes, rates, email…",
                    text: Binding(get: { notes.text(saved: creator.outreachNotes) },
                                  set: { notes.change($0, saved: creator.outreachNotes) }),
                    font: SwissFont.micro,
                    onSubmit: saveNotes
                )
                .frame(maxWidth: 340)

                Button("Save CRM", action: saveNotes)
                    .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                    .disabled(notes.pendingWrite(saved: creator.outreachNotes) == nil)

                Spacer()
            }
        }
        .onChange(of: Data((creator.outreachNotes ?? "").utf8)) { previous, _ in
            notes.reconcile(saved: creator.outreachNotes, previous: previous)
        }
    }
}

struct CreatorTrackingMenu: View {
    @State private var isHovered = false
    let tracksContent: Bool
    let tracksAds: Bool
    var observedHandle: CreatorHandle? = nil
    let onChange: (CreatorTrackingEdit) -> Void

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
                onChange(.content(!tracksContent))
            } label: {
                Label("Track Content", systemImage: tracksContent ? "checkmark.circle.fill" : "circle")
            }

            Button {
                onChange(.ads(!tracksAds))
            } label: {
                Label("Track Ads", systemImage: tracksAds ? "checkmark.circle.fill" : "circle")
            }

            if !(tracksContent && tracksAds) {
                Button {
                    onChange(.set(content: true, ads: true))
                } label: {
                    Label("Track Content + Ads", systemImage: "checkmark.circle.fill")
                }
            }

            if isTracked {
                Divider()
                Button(role: .destructive) {
                    onChange(.set(content: false, ads: false))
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
        .disabled(observedHandle?.isPlaceholder == true)
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}
