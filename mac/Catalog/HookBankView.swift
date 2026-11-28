import AppKit
import SwiftUI

private enum HookBankTab: String, CaseIterable, Identifiable {
    case hooks = "Deconstructed Hooks"
    case voc = "Voice of Customer"

    var id: String { rawValue }
}

struct HookBankView: View {
    let library: Library
    let onOpenVideo: (Video) -> Void

    @State private var activeTab: HookBankTab = .hooks
    @State private var selectedTopic: String? = nil
    @State private var selectedHookType: String? = nil
    @State private var searchText = ""
    @State private var copiedCommentID: String? = nil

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
            for comment in video.savedComments ?? [] {
                if !q.isEmpty && !comment.text.lowercased().contains(q) && !video.handle.canonical.contains(q) {
                    continue
                }
                results.append((video: video, comment: comment))
            }
        }
        return results.sorted { ($0.comment.likes ?? -1) > ($1.comment.likes ?? -1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        SwissKicker("SWIPE FILE")
                        Text("Hook & VoC Bank")
                            .font(SwissFont.displayTitle)
                            .tracking(-0.5)
                            .foregroundStyle(SwissColor.ink)
                    }
                    Spacer()
                    SwissSearchField(
                        placeholder: "Search hooks, OCR text, CTAs, comments…",
                        text: $searchText,
                        width: 270
                    )
                }

                HStack(alignment: .bottom, spacing: 16) {
                    SwissUnderlineTabs(
                        items: [
                            SwissUnderlineTabItem(HookBankTab.hooks, label: "Deconstructed Hooks", count: filteredHookVideos.count),
                            SwissUnderlineTabItem(HookBankTab.voc, label: "Voice of Customer", count: filteredComments.count),
                        ],
                        selection: $activeTab
                    )
                    Spacer()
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
                                        if let fmt = video.creativeFormat ?? decon?.creativeFormat {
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

                                    Button("View") { onOpenVideo(video) }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                        .frame(width: 54, alignment: .trailing)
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
                                    let isCopied = copiedCommentID == entry.comment.id
                                    Button(isCopied ? "Copied" : "Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(entry.comment.text, forType: .string)
                                        let id = entry.comment.id
                                        copiedCommentID = id
                                        Task { @MainActor in
                                            try? await Task.sleep(for: .milliseconds(1600))
                                            if copiedCommentID == id {
                                                copiedCommentID = nil
                                            }
                                        }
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
        .navigationTitle("Hook & VoC Bank")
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
