import Foundation

struct HookBankHook: Identifiable {
    let video: Video
    let topic: String?
    let type: String?
    let format: String?
    let cta: String?
    let brand: String?
    var id: PostKey { video.postKey }

    init?(_ video: Video, topic: String?) {
        type = video.resolvedHookType
        cta = video.resolvedCTA
        brand = CreativeDeconstruction.nonblank(video.brand)
        format = CreativeDeconstruction.nonblank(video.marketingFormat)
            ?? CreativeDeconstruction.nonblank(video.parsedDeconstruction?.creativeFormat)
        guard video.parsedDeconstruction != nil || type != nil || cta != nil || brand != nil || format != nil else { return nil }
        self.video = video
        self.topic = topic ?? video.topic
    }

    var headline: String {
        video.hookSummaryOrTitle ?? CreativeDeconstruction.nonblank(topic) ?? "Post \(video.postId)"
    }

    var angle: String? { CreativeDeconstruction.nonblank(video.parsedDeconstruction?.marketingAngle) }
    var openingText: String? { video.parsedDeconstruction?.openingText.prefix(4).joined(separator: " · ") }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let analysis = video.parsedDeconstruction
        let fields = [headline, video.name, video.handle.display, topic, brand, type, format, cta,
                      angle, analysis?.openingText.joined(separator: " ")]
        return fields.compactMap { $0 }.joined(separator: " ").lowercased().contains(query)
    }

    var teaserCopy: String? { video.hookCopy(includingCTA: true) }
    var teaserSeed: VideoCreatorSeed? {
        teaserCopy.map { VideoCreatorSeed(copy: $0, topic: topic, sourceVideoPath: video.moviePath) }
    }
}

extension CatalogQuote {
    var teaserSeed: VideoCreatorSeed {
        VideoCreatorSeed(copy: comment.text, topic: topic, sourceVideoPath: video.moviePath)
    }
}

struct HookBankRows {
    let hookTypes: [String]
    let hookType: String?
    let hooks: [HookBankHook]
    let quotes: [CatalogQuote]
    let hooksHiddenByFilters: Bool
    let quotesHiddenByFilters: Bool

    var visibleQuotes: ArraySlice<CatalogQuote> { quotes.prefix(100) }

    init(library: Library, topic: String?, selectedHookType: String?, search: String) {
        let videos = library.researchVideos(for: topic)
        let candidates = videos.compactMap { HookBankHook($0, topic: topic) }
        let choices = candidates.compactMap(\.type).sorted().uniqued(by: AnalyticsCore.normalizedTerm)
        hookTypes = choices
        let selectedKey = selectedHookType.map(AnalyticsCore.normalizedTerm)
        let selection = choices.first { AnalyticsCore.normalizedTerm($0) == selectedKey }
        hookType = selection
        let typeKey = selection.map(AnalyticsCore.normalizedTerm)
        let query = AnalyticsCore.normalizedTerm(search)
        hooks = candidates.filter { row in
            (typeKey == nil || row.type.map(AnalyticsCore.normalizedTerm) == typeKey) && row.matches(query)
        }.sorted { Video.byViewsThenKey($0.video, $1.video) }
        quotes = CatalogQuote.ranked(in: videos, topic: topic) { row in
            query.isEmpty || row.comment.text.lowercased().contains(query) || row.video.handle.display.lowercased().contains(query)
        }
        hooksHiddenByFilters = hooks.isEmpty && (!candidates.isEmpty ||
            (topic != nil && library.videos.contains { HookBankHook($0, topic: nil) != nil }))
        quotesHiddenByFilters = quotes.isEmpty && (topic != nil || !query.isEmpty) &&
            library.videos.contains { !$0.usableComments.isEmpty }
    }
}
