import SwiftUI

private enum ScorecardScope: String, CaseIterable, Identifiable {
    case keptNiches = "Kept Niches"
    case allTopics = "All Search Terms"

    var id: String { rawValue }
}

private enum ScorecardFormatFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case tiktok = "TikTok"
    case ytShorts = "YT Shorts"
    case ytLong = "YT Long-Form"

    var id: String { rawValue }
}

private enum ScorecardSort: String, CaseIterable, Identifiable {
    case opportunity = "Opportunity"
    case medianReach = "Median Views"
    case commercialIntent = "Commercial Intent"
    case leastSaturated = "Most Open"
    case breakouts = "Breakouts"

    var id: String { rawValue }
}

private struct FormatSliceMetrics {
    let videoCount: Int
    let outlierCount: Int
    let adCount: Int
    let adPercent: Double
    let topCreatorHandle: String?
    let topCreatorShare: Double?
    let uniqueCreators: Int
    let medianViews: Double?
    let maxViews: Int?
    let opportunityScore: Int
}

private struct NicheScorecardRow: Identifiable {
    let term: String
    let isKeptNiche: Bool
    let tiktokSlice: FormatSliceMetrics
    let ytShortsSlice: FormatSliceMetrics
    let ytLongSlice: FormatSliceMetrics
    let allSlice: FormatSliceMetrics

    var id: String { term.lowercased() }

    func metrics(for format: ScorecardFormatFilter) -> FormatSliceMetrics {
        switch format {
        case .all: allSlice
        case .tiktok: tiktokSlice
        case .ytShorts: ytShortsSlice
        case .ytLong: ytLongSlice
        }
    }

    func concentrationLabel(for format: ScorecardFormatFilter) -> (text: String, color: Color) {
        guard let share = metrics(for: format).topCreatorShare else { return ("No views", .secondary) }
        if share < 0.35 { return ("Open (\((share * 100).formatted(.number.precision(.fractionLength(0))))%)", .green) }
        if share < 0.65 { return ("Moderate (\((share * 100).formatted(.number.precision(.fractionLength(0))))%)", .orange) }
        return ("Dominated (\((share * 100).formatted(.number.precision(.fractionLength(0))))%)", .red)
    }

    func bestChannelLabel(for format: ScorecardFormatFilter) -> (name: String, median: Double, tint: Color)? {
        let candidates: [(String, Double?, Color)] = switch format {
        case .tiktok:
            [("TikTok", tiktokSlice.medianViews, .cyan)]
        case .ytShorts:
            [("YT Shorts", ytShortsSlice.medianViews, .pink)]
        case .ytLong:
            [("YT Long-Form", ytLongSlice.medianViews, .red)]
        case .all:
            [
                ("TikTok", tiktokSlice.medianViews, .cyan),
                ("YT Shorts", ytShortsSlice.medianViews, .pink),
                ("YT Long-Form", ytLongSlice.medianViews, .red),
            ]
        }
        return candidates
            .compactMap { name, med, tint in med.map { (name, $0, tint) } }
            .max { $0.1 < $1.1 }
    }
}

struct NicheScorecardView: View {
    let allTerms: [String]
    let savedNiches: Set<String>
    let library: Library
    let onOpenDashboard: (String) -> Void
    let onToggleSavedNiche: (String) -> Void
    let onBatchRefresh: () -> Void

    @State private var scope: ScorecardScope = .allTopics
    @State private var formatFilter: ScorecardFormatFilter = .all
    @State private var sort: ScorecardSort = .opportunity

    private var candidateTerms: [String] {
        switch scope {
        case .keptNiches:
            return allTerms.filter { savedNiches.contains($0.lowercased()) }
        case .allTopics:
            return allTerms
        }
    }

    private func median(_ values: [Int]) -> Double? {
        let sorted = values.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return Double(sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return Double(sorted[mid])
    }

    private func computeSlice(videos: [Video], outlierCount: Int, medianOverride: Double? = nil) -> FormatSliceMetrics {
        let adCount = videos.filter(\.isLikelyAd).count
        let adPercent = videos.isEmpty ? 0.0 : Double(adCount) / Double(videos.count)

        let withViews = videos.filter { ($0.views ?? 0) > 0 }
        let totalViews = withViews.compactMap(\.views).reduce(0, +)
        let byCreator = Dictionary(grouping: withViews) { $0.handle.lowercased() }
        let topCreator = byCreator
            .map { handle, group in (handle: group.first?.handle ?? handle, views: group.compactMap(\.views).reduce(0, +)) }
            .max { $0.views < $1.views }
        let topShare: Double? = (totalViews > 0 && topCreator != nil)
            ? Double(topCreator!.views) / Double(totalViews)
            : nil

        let med = medianOverride ?? median(videos.compactMap(\.views))
        let bestMed = med ?? 0
        let reachScore = bestMed > 0 ? min(45.0, max(0.0, (log10(bestMed) - 2.0) * 11.25)) : 0.0
        let opennessScore = topShare.map { (1.0 - min(1.0, max(0.0, $0))) * 25.0 } ?? 10.0
        let breakoutRate = videos.isEmpty ? 0.0 : Double(outlierCount) / Double(videos.count)
        let breakoutScore = min(15.0, breakoutRate * 60.0)
        let commercialScore = min(15.0, adPercent * 75.0)
        let score = videos.isEmpty ? 0 : Int((reachScore + opennessScore + breakoutScore + commercialScore).rounded())

        return FormatSliceMetrics(
            videoCount: videos.count,
            outlierCount: outlierCount,
            adCount: adCount,
            adPercent: adPercent,
            topCreatorHandle: topCreator?.handle,
            topCreatorShare: topShare,
            uniqueCreators: Set(videos.map { $0.handle.lowercased() }).count,
            medianViews: med,
            maxViews: videos.compactMap(\.views).max(),
            opportunityScore: score
        )
    }

    private func buildRow(for term: String) -> NicheScorecardRow {
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let videos = library.videos.filter { video in
            let inTopic = video.topic?.lowercased().contains(q) == true
            let inTitle = video.title?.lowercased().contains(q) == true
            let inTags = video.hashtags.contains { $0.contains(q) }
            return inTopic || inTitle || inTags
        }
        let tiktok = videos.filter { $0.platform == "tiktok" }
        let ytShorts = videos.filter { $0.platform == "youtube" && $0.isYouTubeShort }
        let ytLong = videos.filter { $0.platform == "youtube" && !$0.isYouTubeShort }

        let ttOutliers = CohortOutlierDetector.detect(in: tiktok.map {
            OutlierMetricItem(id: $0.id, views: $0.views, likes: $0.likes, comments: $0.comments, shares: $0.shares)
        }).count
        let ytShortOutliers = CohortOutlierDetector.detect(in: ytShorts.map {
            OutlierMetricItem(id: $0.id, views: $0.views, likes: $0.likes, comments: $0.comments, shares: $0.shares)
        }).count
        let ytLongOutliers = CohortOutlierDetector.detect(in: ytLong.map {
            OutlierMetricItem(id: $0.id, views: $0.views, likes: $0.likes, comments: $0.comments, shares: $0.shares)
        }).count

        let ttSlice = computeSlice(videos: tiktok, outlierCount: ttOutliers)
        let ytShortSlice = computeSlice(videos: ytShorts, outlierCount: ytShortOutliers)
        let ytLongSlice = computeSlice(videos: ytLong, outlierCount: ytLongOutliers)
        let bestAllMed = [ttSlice.medianViews, ytShortSlice.medianViews, ytLongSlice.medianViews].compactMap { $0 }.max()
        let allSlice = computeSlice(
            videos: videos,
            outlierCount: ttOutliers + ytShortOutliers + ytLongOutliers,
            medianOverride: bestAllMed
        )

        return NicheScorecardRow(
            term: term,
            isKeptNiche: savedNiches.contains(q),
            tiktokSlice: ttSlice,
            ytShortsSlice: ytShortSlice,
            ytLongSlice: ytLongSlice,
            allSlice: allSlice
        )
    }

    private var rows: [NicheScorecardRow] {
        let built = candidateTerms.map(buildRow)
        let activeFormat = formatFilter
        switch sort {
        case .opportunity:
            return built.sorted {
                let l = $0.metrics(for: activeFormat)
                let r = $1.metrics(for: activeFormat)
                return l.opportunityScore != r.opportunityScore ? l.opportunityScore > r.opportunityScore : l.videoCount > r.videoCount
            }
        case .medianReach:
            return built.sorted {
                ($0.metrics(for: activeFormat).medianViews ?? -1) > ($1.metrics(for: activeFormat).medianViews ?? -1)
            }
        case .commercialIntent:
            return built.sorted {
                let l = $0.metrics(for: activeFormat)
                let r = $1.metrics(for: activeFormat)
                return l.adPercent != r.adPercent ? l.adPercent > r.adPercent : l.adCount > r.adCount
            }
        case .leastSaturated:
            return built.sorted {
                ($0.metrics(for: activeFormat).topCreatorShare ?? 2.0) < ($1.metrics(for: activeFormat).topCreatorShare ?? 2.0)
            }
        case .breakouts:
            return built.sorted {
                let l = $0.metrics(for: activeFormat)
                let r = $1.metrics(for: activeFormat)
                return l.outlierCount != r.outlierCount ? l.outlierCount > r.outlierCount : l.videoCount > r.videoCount
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider()
            if rows.isEmpty {
                ContentUnavailableView {
                    Label(
                        scope == .keptNiches ? "No Kept Niches Yet" : "No Saved Search Terms Yet",
                        systemImage: "tablecells"
                    )
                } description: {
                    Text(scope == .keptNiches
                        ? "Click Keep as Niche on any Research Dashboard (or switch to All Search Terms above) to compare niches side-by-side."
                        : "Scrape a keyword in Niche Explorer on TikTok or YouTube to populate the Niche Scorecard.")
                } actions: {
                    if scope == .keptNiches && !allTerms.isEmpty {
                        Button("Show All Search Terms (\(allTerms.count))") {
                            scope = .allTopics
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        highlightsRow
                        scorecardTable
                        legendFooter
                    }
                    .padding(18)
                    .frame(maxWidth: 1120, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .navigationTitle("Compare Niches")
        .onAppear {
            if savedNiches.count >= 2 {
                scope = .keptNiches
            } else {
                scope = .allTopics
            }
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Niche Scorecard")
                        .font(.title2.bold())
                    Text("Compare saved niches side-by-side — switch between TikTok, YT Shorts, and YT Long-Form for format-isolated creators, concentration, and scores")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Scope", selection: $scope) {
                    Text("Kept Niches (\(allTerms.filter { savedNiches.contains($0.lowercased()) }.count))").tag(ScorecardScope.keptNiches)
                    Text("All Search Terms (\(allTerms.count))").tag(ScorecardScope.allTopics)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize(horizontal: true, vertical: false)

                Button("Refresh All", systemImage: "arrow.trianglehead.2.clockwise.rotate.90") {
                    onBatchRefresh()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help("Record fresh snapshots across your saved niches and tracked creators")
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("Format").font(.caption).foregroundStyle(.secondary)
                    Picker("Format", selection: $formatFilter) {
                        ForEach(ScorecardFormatFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }

                Text(formatFilter == .all
                    ? "All formats combined — pick TikTok, YT Shorts, or YT Long-Form for format-specific creator counts & concentration"
                    : "Creators, median reach, breakouts & concentration computed strictly within \(formatFilter.rawValue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                Picker("Sort", selection: $sort) {
                    ForEach(ScorecardSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .controlSize(.small)
                .frame(maxWidth: 165)
            }
        }
        .padding(14)
    }

    private var highlightsRow: some View {
        let active = formatFilter
        let bestReach = rows.max { ($0.bestChannelLabel(for: active)?.median ?? -1) < ($1.bestChannelLabel(for: active)?.median ?? -1) }
        let mostOpen = rows.filter { $0.metrics(for: active).topCreatorShare != nil }.min {
            ($0.metrics(for: active).topCreatorShare ?? 1) < ($1.metrics(for: active).topCreatorShare ?? 1)
        }
        let highestCommercial = rows.max { $0.metrics(for: active).adPercent < $1.metrics(for: active).adPercent }
        let topAdMetrics = highestCommercial?.metrics(for: active)

        return HStack(spacing: 12) {
            highlightCard(
                title: "Highest Median Reach (\(active.rawValue))",
                term: bestReach?.term ?? "—",
                detail: bestReach?.bestChannelLabel(for: active).map { "\($0.name): \(formatCompact($0.median)) med" } ?? "No views yet",
                icon: "chart.bar.fill",
                tint: .cyan
            )
            highlightCard(
                title: "Most Open (\(active.rawValue))",
                term: mostOpen?.term ?? "—",
                detail: mostOpen.map { "\($0.concentrationLabel(for: active).text) · \($0.metrics(for: active).uniqueCreators) creators" } ?? "Need view data",
                icon: "person.3.fill",
                tint: .green
            )
            highlightCard(
                title: "Highest Commercial Intent",
                term: (topAdMetrics?.adCount ?? 0) > 0 ? (highestCommercial?.term ?? "—") : "None yet",
                detail: (topAdMetrics?.adCount ?? 0) > 0
                    ? "\(((topAdMetrics?.adPercent ?? 0) * 100).formatted(.number.precision(.fractionLength(0))))% ads (\(topAdMetrics?.adCount ?? 0) posts)"
                    : "Scrape or tag sponsored posts",
                icon: "megaphone.fill",
                tint: .orange
            )
        }
    }

    private func highlightCard(title: String, term: String, detail: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(tint)
            Text(term)
                .font(.headline)
                .lineLimit(1)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var scorecardTable: some View {
        let active = formatFilter
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Niche / Topic").frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)
                Text("Score").frame(width: 56, alignment: .trailing)
                if active == .all {
                    Text("TikTok Med").frame(width: 88, alignment: .trailing)
                    Text("YT Shorts").frame(width: 88, alignment: .trailing)
                    Text("YT Long").frame(width: 88, alignment: .trailing)
                } else {
                    Text("\(active.rawValue) Med").frame(width: 112, alignment: .trailing)
                    Text("Top Video").frame(width: 92, alignment: .trailing)
                }
                Text("Breakouts").frame(width: 74, alignment: .trailing)
                Text("Ads %").frame(width: 60, alignment: .trailing)
                Text("Concentration").frame(width: 132, alignment: .trailing)
                Text("").frame(width: 54)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            ForEach(rows) { row in
                let slice = row.metrics(for: active)
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Button {
                            onToggleSavedNiche(row.term)
                        } label: {
                            Image(systemName: row.isKeptNiche ? "star.fill" : "star")
                                .foregroundStyle(row.isKeptNiche ? .yellow : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(row.isKeptNiche ? "Remove from Niche section" : "Keep as Niche")

                        VStack(alignment: .leading, spacing: 3) {
                            Button {
                                onOpenDashboard(row.term)
                            } label: {
                                Text(row.term)
                                    .font(.callout.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)

                            Text("\(slice.videoCount) video\(slice.videoCount == 1 ? "" : "s") · \(slice.uniqueCreators) creator\(slice.uniqueCreators == 1 ? "" : "s")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if active == .all {
                                HStack(spacing: 5) {
                                    if row.tiktokSlice.videoCount > 0 {
                                        miniFormatScorePill("TT \(row.tiktokSlice.opportunityScore)", color: .cyan)
                                    }
                                    if row.ytShortsSlice.videoCount > 0 {
                                        miniFormatScorePill("Shorts \(row.ytShortsSlice.opportunityScore)", color: .pink)
                                    }
                                    if row.ytLongSlice.videoCount > 0 {
                                        miniFormatScorePill("Long \(row.ytLongSlice.opportunityScore)", color: .red)
                                    }
                                }
                            }
                        }
                    }
                    .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)

                    scoreBadge(slice.opportunityScore)
                        .frame(width: 56, alignment: .trailing)

                    if active == .all {
                        metricCell(median: row.tiktokSlice.medianViews, count: row.tiktokSlice.videoCount, creators: row.tiktokSlice.uniqueCreators)
                            .frame(width: 88, alignment: .trailing)
                        metricCell(median: row.ytShortsSlice.medianViews, count: row.ytShortsSlice.videoCount, creators: row.ytShortsSlice.uniqueCreators)
                            .frame(width: 88, alignment: .trailing)
                        metricCell(median: row.ytLongSlice.medianViews, count: row.ytLongSlice.videoCount, creators: row.ytLongSlice.uniqueCreators)
                            .frame(width: 88, alignment: .trailing)
                    } else {
                        metricCell(median: slice.medianViews, count: slice.videoCount, creators: slice.uniqueCreators)
                            .frame(width: 112, alignment: .trailing)
                        Text(slice.maxViews.map { formatCompact(Double($0)) } ?? "—")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(slice.maxViews != nil ? .primary : .secondary)
                            .frame(width: 92, alignment: .trailing)
                    }

                    Text(slice.outlierCount > 0 ? "\(slice.outlierCount)" : "—")
                        .font(.callout.monospacedDigit().weight(slice.outlierCount > 0 ? .semibold : .regular))
                        .foregroundStyle(slice.outlierCount > 0 ? .purple : .secondary)
                        .frame(width: 74, alignment: .trailing)

                    Text(slice.adCount > 0 ? "\((slice.adPercent * 100).formatted(.number.precision(.fractionLength(0))))%" : "0%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(slice.adCount > 0 ? .orange : .secondary)
                        .frame(width: 60, alignment: .trailing)

                    let conc = row.concentrationLabel(for: active)
                    Text(conc.text)
                        .font(.caption2.weight(.semibold))
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(conc.color.opacity(0.15), in: Capsule())
                        .foregroundStyle(conc.color)
                        .help(slice.topCreatorHandle.map { "Top \(active.rawValue) creator @\($0) holds this share of views" } ?? "No views recorded yet")
                        .frame(width: 132, alignment: .trailing)

                    Button("Open") {
                        onOpenDashboard(row.term)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: 54, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                Divider()
            }
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func miniFormatScorePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.monospacedDigit().weight(.semibold))
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private func scoreBadge(_ score: Int) -> some View {
        let color: Color = score >= 65 ? .green : (score >= 40 ? .blue : .secondary)
        return Text("\(score)")
            .font(.callout.monospacedDigit().bold())
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private func metricCell(median: Double?, count: Int, creators: Int) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(median.map(formatCompact) ?? "—")
                .font(.callout.monospacedDigit().weight(median != nil ? .semibold : .regular))
                .foregroundStyle(median != nil ? .primary : .secondary)
            Text(count > 0 ? "n=\(count) · \(creators)c" : "unscraped")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var legendFooter: some View {
        Text("Opportunity Score (0–100) weights median reach (45%), creator openness (25%), breakout rate (15%), and commercial ad signal (15%) strictly within the selected Format tab. Cell sub-labels show n=videos · c=unique creators in that format.")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    private func formatCompact(_ value: Double) -> String {
        if value >= 1_000_000 {
            return "\((value / 1_000_000).formatted(.number.precision(.fractionLength(1))))M"
        }
        if value >= 1_000 {
            return "\((value / 1_000).formatted(.number.precision(.fractionLength(1))))K"
        }
        return "\(Int(value.rounded()))"
    }
}
