import SwiftUI
import UniformTypeIdentifiers

private enum ScorecardScope: String, CaseIterable, Identifiable {
    case keptNiches = "Kept Niches"
    case allTopics = "All Terms"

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
        guard let share = metrics(for: format).topCreatorShare else { return ("—", SwissColor.inkTertiary) }
        let pct = (share * 100).formatted(.number.precision(.fractionLength(0)))
        if share < 0.35 { return ("Open · \(pct)%", SwissColor.positive) }
        if share < 0.65 { return ("Moderate · \(pct)%", SwissColor.caution) }
        return ("Dominated · \(pct)%", SwissColor.accent)
    }

    func bestChannelLabel(for format: ScorecardFormatFilter) -> (name: String, median: Double)? {
        let candidates: [(String, Double?)] = switch format {
        case .tiktok:
            [("TikTok", tiktokSlice.medianViews)]
        case .ytShorts:
            [("YT Shorts", ytShortsSlice.medianViews)]
        case .ytLong:
            [("YT Long-Form", ytLongSlice.medianViews)]
        case .all:
            [
                ("TikTok", tiktokSlice.medianViews),
                ("YT Shorts", ytShortsSlice.medianViews),
                ("YT Long-Form", ytLongSlice.medianViews),
            ]
        }
        return candidates
            .compactMap { name, med in med.map { (name, $0) } }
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
            SwissHairline()
            if rows.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SwissKicker(scope == .keptNiches ? "NO KEPT NICHES" : "EMPTY")
                    Text(scope == .keptNiches ? "No kept niches to compare yet" : "No saved search terms yet")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SwissColor.ink)
                    Text(scope == .keptNiches
                        ? "Keep niches from any Research Dashboard, or switch scope to All Terms."
                        : "Scrape a keyword in Niche Explorer on TikTok or YouTube to populate the scorecard.")
                        .font(SwissFont.body)
                        .foregroundStyle(SwissColor.inkSecondary)
                    if scope == .keptNiches && !allTerms.isEmpty {
                        Button("Show All Terms (\(allTerms.count))") {
                            scope = .allTopics
                        }
                        .buttonStyle(SwissPrimaryButtonStyle())
                        .padding(.top, 4)
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                GeometryReader { geo in
                    let availableWidth = max(320, geo.size.width - 56)
                    let minTableWidth: CGFloat = formatFilter == .all ? 820 : 720
                    let tableWidth = max(availableWidth, minTableWidth)

                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 26) {
                            highlightsRow
                                .frame(width: availableWidth, alignment: .leading)

                            ScrollView(.horizontal, showsIndicators: availableWidth < minTableWidth) {
                                scorecardTable(totalWidth: tableWidth)
                                    .frame(width: tableWidth, alignment: .leading)
                            }
                            .frame(width: availableWidth, alignment: .leading)

                            legendFooter
                                .frame(width: availableWidth, alignment: .leading)
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 24)
                        .frame(width: geo.size.width, alignment: .leading)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(SwissColor.canvas)
        .navigationTitle("Compare Niches")
        .onAppear {
            scope = savedNiches.count >= 2 ? .keptNiches : .allTopics
        }
    }

    private var headerBar: some View {
        let keptCount = allTerms.filter { savedNiches.contains($0.lowercased()) }.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("NICHE SCORECARD")
                    Text("Compare Niches")
                        .font(SwissFont.displayTitle)
                        .tracking(-0.5)
                        .foregroundStyle(SwissColor.ink)
                }

                Spacer(minLength: 12)

                SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    Button("Kept (\(keptCount))") { scope = .keptNiches }
                        .buttonStyle(SwissOutlineButtonStyle(active: scope == .keptNiches, compact: true))
                    Button("All Terms (\(allTerms.count))") { scope = .allTopics }
                        .buttonStyle(SwissOutlineButtonStyle(active: scope == .allTopics, compact: true))
                    Button("Export CSV") { exportCSV() }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        .disabled(rows.isEmpty)
                    Button("Refresh All") { onBatchRefresh() }
                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                        .help("Record fresh snapshots across saved niches and tracked creators")
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            HStack(alignment: .bottom, spacing: 16) {
                SwissUnderlineTabs(
                    items: ScorecardFormatFilter.allCases.map { SwissUnderlineTabItem($0, label: $0.rawValue) },
                    selection: $formatFilter
                )

                Spacer(minLength: 12)

                HStack(spacing: 6) {
                    SwissKicker("Sort")
                    Picker("Sort", selection: $sort) {
                        ForEach(ScorecardSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 140)
                }
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .background(SwissColor.surface)
    }

    private var highlightsRow: some View {
        let active = formatFilter
        let bestReach = rows.max { ($0.bestChannelLabel(for: active)?.median ?? -1) < ($1.bestChannelLabel(for: active)?.median ?? -1) }
        let mostOpen = rows.filter { $0.metrics(for: active).topCreatorShare != nil }.min {
            ($0.metrics(for: active).topCreatorShare ?? 1) < ($1.metrics(for: active).topCreatorShare ?? 1)
        }
        let highestCommercial = rows.max { $0.metrics(for: active).adPercent < $1.metrics(for: active).adPercent }
        let topAdMetrics = highestCommercial?.metrics(for: active)

        return SwissKPIStrip(items: [
            SwissKPIItem(
                label: "Highest Median Reach · \(active.rawValue)",
                value: bestReach?.term ?? "—",
                detail: bestReach?.bestChannelLabel(for: active).map { "\($0.name) · \(SwissNumber.compact($0.median)) med" } ?? "No views yet"
            ),
            SwissKPIItem(
                label: "Most Open · \(active.rawValue)",
                value: mostOpen?.term ?? "—",
                detail: mostOpen.map { "\($0.concentrationLabel(for: active).text) · \($0.metrics(for: active).uniqueCreators) creators" } ?? "Need view data"
            ),
            SwissKPIItem(
                label: "Highest Commercial Intent",
                value: (topAdMetrics?.adCount ?? 0) > 0 ? (highestCommercial?.term ?? "—") : "—",
                detail: (topAdMetrics?.adCount ?? 0) > 0
                    ? "\(((topAdMetrics?.adPercent ?? 0) * 100).formatted(.number.precision(.fractionLength(0))))% ads (\(topAdMetrics?.adCount ?? 0) posts)"
                    : "No sponsored posts yet",
                emphasize: (topAdMetrics?.adCount ?? 0) > 0
            ),
        ])
    }

    private func scorecardTable(totalWidth: CGFloat) -> some View {
        let active = formatFilter
        let scale = max(1.0, min(1.65, totalWidth / 920.0))
        let scoreW: CGFloat = (54 * scale).rounded()
        let channelW: CGFloat = (86 * scale).rounded()
        let singleMedW: CGFloat = (120 * scale).rounded()
        let topVidW: CGFloat = (96 * scale).rounded()
        let breakoutW: CGFloat = (74 * scale).rounded()
        let adsW: CGFloat = (54 * scale).rounded()
        let concW: CGFloat = (130 * scale).rounded()
        let actionW: CGFloat = 58

        return VStack(alignment: .leading, spacing: 0) {
            SwissTableHeaderRow {
                Text("NICHE / TOPIC").frame(maxWidth: .infinity, alignment: .leading)
                Text("SCORE").frame(width: scoreW, alignment: .trailing)
                if active == .all {
                    Text("TIKTOK").frame(width: channelW, alignment: .trailing)
                    Text("YT SHORTS").frame(width: channelW, alignment: .trailing)
                    Text("YT LONG").frame(width: channelW, alignment: .trailing)
                } else {
                    Text("\(active.rawValue.uppercased()) MED").frame(width: singleMedW, alignment: .trailing)
                    Text("TOP VIDEO").frame(width: topVidW, alignment: .trailing)
                }
                Text("BREAKOUTS").frame(width: breakoutW, alignment: .trailing)
                Text("ADS").frame(width: adsW, alignment: .trailing)
                Text("CONCENTRATION").frame(width: concW, alignment: .trailing)
                Text("").frame(width: actionW)
            }

            ForEach(rows) { row in
                let slice = row.metrics(for: active)
                HStack(spacing: 12) {
                    HStack(alignment: .top, spacing: 8) {
                        Button {
                            onToggleSavedNiche(row.term)
                        } label: {
                            Image(systemName: row.isKeptNiche ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundStyle(row.isKeptNiche ? SwissColor.accent : SwissColor.inkTertiary)
                                .padding(.top, 2)
                        }
                        .buttonStyle(.plain)
                        .help(row.isKeptNiche ? "Remove from Niche section" : "Keep as Niche")

                        VStack(alignment: .leading, spacing: 3) {
                            Button {
                                onOpenDashboard(row.term)
                            } label: {
                                Text(row.term)
                                    .font(SwissFont.bodyStrong)
                                    .foregroundStyle(SwissColor.ink)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)

                            HStack(spacing: 6) {
                                Text("\(slice.videoCount) vid · \(slice.uniqueCreators) cr")
                                    .font(SwissFont.microTabular)
                                    .foregroundStyle(SwissColor.inkSecondary)

                                if active == .all {
                                    let parts: [String] = [
                                        row.tiktokSlice.videoCount > 0 ? "TT \(row.tiktokSlice.opportunityScore)" : nil,
                                        row.ytShortsSlice.videoCount > 0 ? "SH \(row.ytShortsSlice.opportunityScore)" : nil,
                                        row.ytLongSlice.videoCount > 0 ? "LG \(row.ytLongSlice.opportunityScore)" : nil,
                                    ].compactMap { $0 }
                                    if !parts.isEmpty {
                                        Text("· \(parts.joined(separator: " / "))")
                                            .font(SwissFont.kicker.monospacedDigit())
                                            .foregroundStyle(SwissColor.inkTertiary)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    scoreCell(slice.opportunityScore)
                        .frame(width: scoreW, alignment: .trailing)

                    if active == .all {
                        metricCell(median: row.tiktokSlice.medianViews, count: row.tiktokSlice.videoCount, creators: row.tiktokSlice.uniqueCreators)
                            .frame(width: channelW, alignment: .trailing)
                        metricCell(median: row.ytShortsSlice.medianViews, count: row.ytShortsSlice.videoCount, creators: row.ytShortsSlice.uniqueCreators)
                            .frame(width: channelW, alignment: .trailing)
                        metricCell(median: row.ytLongSlice.medianViews, count: row.ytLongSlice.videoCount, creators: row.ytLongSlice.uniqueCreators)
                            .frame(width: channelW, alignment: .trailing)
                    } else {
                        metricCell(median: slice.medianViews, count: slice.videoCount, creators: slice.uniqueCreators)
                            .frame(width: singleMedW, alignment: .trailing)
                        Text(slice.maxViews.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabular)
                            .foregroundStyle(slice.maxViews != nil ? SwissColor.ink : SwissColor.inkTertiary)
                            .frame(width: topVidW, alignment: .trailing)
                    }

                    Text(slice.outlierCount > 0 ? "\(slice.outlierCount)" : "—")
                        .font(slice.outlierCount > 0 ? SwissFont.tabularStrong : SwissFont.tabular)
                        .foregroundStyle(slice.outlierCount > 0 ? SwissColor.accent : SwissColor.inkTertiary)
                        .frame(width: breakoutW, alignment: .trailing)

                    Text(slice.adCount > 0 ? "\((slice.adPercent * 100).formatted(.number.precision(.fractionLength(0))))%" : "0%")
                        .font(SwissFont.tabular)
                        .foregroundStyle(slice.adCount > 0 ? SwissColor.caution : SwissColor.inkTertiary)
                        .frame(width: adsW, alignment: .trailing)

                    let conc = row.concentrationLabel(for: active)
                    Text(conc.text)
                        .font(SwissFont.microTabular)
                        .foregroundStyle(conc.color)
                        .help(slice.topCreatorHandle.map { "Top \(active.rawValue) creator @\($0) holds this share of views" } ?? "No views recorded yet")
                        .frame(width: concW, alignment: .trailing)

                    Button("Open") {
                        onOpenDashboard(row.term)
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .frame(width: actionW, alignment: .trailing)
                }
                .padding(.vertical, 10)
                SwissHairline()
            }
        }
    }

    private func scoreCell(_ score: Int) -> some View {
        let color: Color = score >= 65 ? SwissColor.accent : (score >= 40 ? SwissColor.ink : SwissColor.inkTertiary)
        return Text("\(score)")
            .font(.system(size: 14, weight: .bold).monospacedDigit())
            .foregroundStyle(color)
    }

    private func metricCell(median: Double?, count: Int, creators: Int) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(median.map(SwissNumber.compact) ?? "—")
                .font(median != nil ? SwissFont.tabularStrong : SwissFont.tabular)
                .foregroundStyle(median != nil ? SwissColor.ink : SwissColor.inkTertiary)
            Text(count > 0 ? "n=\(count) · \(creators)c" : "—")
                .font(SwissFont.kicker.monospacedDigit())
                .foregroundStyle(SwissColor.inkTertiary)
        }
    }

    private var legendFooter: some View {
        Text("Opportunity Score (0–100): median reach 45% · creator openness 25% · breakout rate 15% · ad signal 15%, computed within the selected format tab.")
            .font(SwissFont.micro)
            .foregroundStyle(SwissColor.inkSecondary)
    }

    @MainActor
    private func exportCSV() {
        let active = formatFilter
        var lines = [
            "Term,Kept Niche,Format,Opportunity Score,Videos,Unique Creators,TikTok Median,YT Shorts Median,YT Long Median,Breakouts,Ads %,Top Creator Share %"
        ]
        for row in rows {
            let s = row.metrics(for: active)
            let cols: [String] = [
                ResearchExporter.csvEscape(row.term),
                row.isKeptNiche ? "yes" : "no",
                active.rawValue,
                "\(s.opportunityScore)",
                "\(s.videoCount)",
                "\(s.uniqueCreators)",
                row.tiktokSlice.medianViews.map { "\(Int($0.rounded()))" } ?? "",
                row.ytShortsSlice.medianViews.map { "\(Int($0.rounded()))" } ?? "",
                row.ytLongSlice.medianViews.map { "\(Int($0.rounded()))" } ?? "",
                "\(s.outlierCount)",
                "\((s.adPercent * 100).formatted(.number.precision(.fractionLength(1))))",
                s.topCreatorShare.map { "\(($0 * 100).formatted(.number.precision(.fractionLength(1))))" } ?? "",
            ]
            lines.append(cols.joined(separator: ","))
        }
        _ = ResearchExporter.saveText(
            lines.joined(separator: "\n"),
            defaultFilename: "niche-scorecard-\(active.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")).csv",
            fileType: .commaSeparatedText
        )
    }
}
