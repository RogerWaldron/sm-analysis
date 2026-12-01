import Charts
import SwiftUI

private enum TrafficChartViewMode: String, CaseIterable, Identifiable {
    case compare = "Compare"
    case distribution = "Distribution"
    case trend = "Trend"

    var id: String { rawValue }
}

enum TrafficCompareMetric: String, CaseIterable, Identifiable {
    case median = "Median"
    case totalSplit = "Organic vs Ads"
    case velocity = "Views/Day"
    case ceiling = "Ceiling"

    var id: String { rawValue }
}

private enum TrafficFormatScope: String, CaseIterable, Identifiable {
    case allThree = "3-Way"
    case shortFormOnly = "Short-Form"

    var id: String { rawValue }
}

struct TrafficSeriesSummary: Identifiable {
    let id: String
    let label: String
    let platform: Platform
    let tint: Color
    let totalCount: Int
    let sampledCount: Int
    let medianViews: Double
    let totalViews: Double
    let organicViews: Double
    let sponsoredViews: Double
    let velocityCount: Int
    let medianVelocity: Double
    let maxViews: Double
    let outlierCount: Int
}

struct PlatformMetricBar: Identifiable {
    let id: String
    let series: String
    let category: String
    let value: Double
    let sampleCount: Int
}

private struct DistributionPoint: Identifiable {
    let id: String
    let series: String
    let handle: CreatorHandle
    let title: String
    let views: Int
    let logViews: Double
    let kind: String
}

struct TrendPoint: Identifiable {
    let id: String
    let series: String
    let date: Date
    let totalViews: Double
    let videoCount: Int
}

struct PlatformTrafficChartCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let term: String
    let allTermVideos: [Video]
    @Binding var selectedPlatform: Platform
    @Binding var selectedYouTubeTab: YouTubeFormatTab
    let onScrapePlatform: (Platform) -> Void

    @State private var viewMode: TrafficChartViewMode = .compare
    @State private var compareMetric: TrafficCompareMetric = .median
    @State private var formatScope: TrafficFormatScope = .allThree
    @State private var matchTopN = true

    private var tiktokVideos: [Video] { allTermVideos.filter { $0.platform == .tiktok } }
    private var youtubeShortVideos: [Video] { allTermVideos.filter { $0.platform == .youtube && $0.isYouTubeShort } }
    private var youtubeLongVideos: [Video] { allTermVideos.filter { $0.platform == .youtube && !$0.isYouTubeShort } }

    private var activeSeriesBuckets: [(label: String, platform: Platform, tint: Color, videos: [Video])] {
        switch formatScope {
        case .shortFormOnly:
            return [
                ("TikTok", .tiktok, SwissColor.seriesPrimary, tiktokVideos),
                ("YouTube Shorts", .youtube, SwissColor.accent, youtubeShortVideos),
            ]
        case .allThree:
            return [
                ("TikTok", .tiktok, SwissColor.seriesPrimary, tiktokVideos),
                ("YouTube Shorts", .youtube, SwissColor.accent, youtubeShortVideos),
                ("YouTube Long-Form", .youtube, SwissColor.seriesSecondary, youtubeLongVideos),
            ]
        }
    }

    private var matchedSampleLimit: Int? {
        guard matchTopN else { return nil }
        let nonEmptyViewCounts = activeSeriesBuckets.map { bucket in
            bucket.videos.filter { $0.views != nil }.count
        }.filter { $0 > 0 }
        guard nonEmptyViewCounts.count >= 2, let minCount = nonEmptyViewCounts.min() else {
            return nil
        }
        return min(minCount, 15)
    }

    private func sampledVideos(from videos: [Video], limit: Int?) -> [Video] {
        guard let limit else { return videos }
        let sorted = videos.sorted { ($0.views ?? -1) > ($1.views ?? -1) }
        return Array(sorted.prefix(limit))
    }

    var seriesSummaries: [TrafficSeriesSummary] {
        let limit = matchedSampleLimit
        return activeSeriesBuckets.map { bucket in
            let slice = sampledVideos(from: bucket.videos, limit: limit)
            let views = slice.compactMap(\.views)
            let organicViews = slice.filter { !$0.isLikelyAd }.compactMap(\.views).reduce(0.0) { $0 + Double($1) }
            let sponsoredViews = slice.filter(\.isLikelyAd).compactMap(\.views).reduce(0.0) { $0 + Double($1) }
            let velocities = slice.compactMap(\.viewsPerDay)
            let outliers = CohortOutlierDetector.detect(in: slice.map {
                OutlierMetricItem(id: $0.id, video: $0)
            })
            return TrafficSeriesSummary(
                id: bucket.label,
                label: bucket.label,
                platform: bucket.platform,
                tint: bucket.tint,
                totalCount: bucket.videos.count,
                sampledCount: views.count,
                medianViews: AnalyticsCore.median(views.map(Double.init), includingZero: true) ?? 0,
                totalViews: organicViews + sponsoredViews,
                organicViews: organicViews,
                sponsoredViews: sponsoredViews,
                velocityCount: velocities.count,
                medianVelocity: AnalyticsCore.median(velocities, includingZero: true) ?? 0,
                maxViews: Double(views.max() ?? 0),
                outlierCount: outliers.count
            )
        }
    }

    static func compareBars(_ summaries: [TrafficSeriesSummary], metric: TrafficCompareMetric) -> [PlatformMetricBar] {
        let samples = summaries.filter { metric == .velocity ? $0.velocityCount > 0 : $0.sampledCount > 0 }
        switch metric {
        case .median:
            return samples.map {
                PlatformMetricBar(id: "\($0.id)-med", series: $0.label, category: "Median", value: $0.medianViews, sampleCount: $0.sampledCount)
            }
        case .totalSplit:
            return samples.flatMap { s in
                [
                    PlatformMetricBar(id: "\(s.id)-org", series: s.label, category: "Organic", value: s.organicViews, sampleCount: s.sampledCount),
                    PlatformMetricBar(id: "\(s.id)-ad", series: s.label, category: "Sponsored / Ad", value: s.sponsoredViews, sampleCount: s.sampledCount),
                ]
            }
        case .velocity:
            return samples.map {
                PlatformMetricBar(id: "\($0.id)-vel", series: $0.label, category: "Views/Day", value: $0.medianVelocity, sampleCount: $0.velocityCount)
            }
        case .ceiling:
            return samples.map {
                PlatformMetricBar(id: "\($0.id)-max", series: $0.label, category: "Top Views", value: $0.maxViews, sampleCount: $0.sampledCount)
            }
        }
    }

    private var distributionPoints: [DistributionPoint] {
        let limit = matchedSampleLimit
        var points: [DistributionPoint] = []
        for bucket in activeSeriesBuckets {
            let slice = sampledVideos(from: bucket.videos, limit: limit)
            let outliers = CohortOutlierDetector.detect(in: slice.map {
                OutlierMetricItem(id: $0.id, video: $0)
            })
            for video in slice {
                guard let views = video.views else { continue }
                let kind: String
                if outliers[video.id] != nil {
                    kind = "Outlier"
                } else if video.isLikelyAd {
                    kind = "Sponsored / Ad"
                } else {
                    kind = "Organic"
                }
                points.append(DistributionPoint(
                    id: "\(bucket.label):\(video.id)",
                    series: bucket.label,
                    handle: video.handle,
                    title: video.name,
                    views: views,
                    logViews: log10(1 + Double(views)),
                    kind: kind
                ))
            }
        }
        return points
    }

    var trendData: (points: [TrendPoint], usesPublishDate: Bool) {
        let limit = matchedSampleLimit
        let activePairs: [(series: String, video: Video)] = activeSeriesBuckets.flatMap { bucket in
            sampledVideos(from: bucket.videos, limit: limit).map { (bucket.label, $0) }
        }
        let withPublish = activePairs.filter { $0.video.publishedAt != nil && $0.video.views != nil }
        let usePublish = withPublish.count >= 3
        let cal = Calendar.current
        var buckets: [String: (series: String, date: Date, views: Double, count: Int)] = [:]
        func add(_ views: Int, series: String, date: Date) {
            let key = "\(series):\(Int(date.timeIntervalSince1970))"
            var entry = buckets[key] ?? (series, date, 0, 0)
            entry.views += Double(views)
            entry.count += 1
            buckets[key] = entry
        }

        if usePublish {
            for (series, video) in withPublish {
                guard let published = video.publishedAt, let views = video.views else { continue }
                let date = Date(timeIntervalSince1970: published)
                let month = cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? date
                add(views, series: series, date: month)
            }
        } else {
            for (series, video) in activePairs {
                if let snapshots = video.snapshots, !snapshots.isEmpty {
                    var latestByDay: [Date: (time: Double, views: Int)] = [:]
                    for snapshot in snapshots {
                        guard let views = snapshot.views else { continue }
                        let day = cal.startOfDay(for: snapshot.date)
                        if let latest = latestByDay[day], latest.time > snapshot.checkedAt { continue }
                        latestByDay[day] = (snapshot.checkedAt, views)
                    }
                    for (day, last) in latestByDay { add(last.views, series: series, date: day) }
                } else if let views = video.views {
                    let day = cal.startOfDay(for: Date(timeIntervalSince1970: video.checkedAt))
                    add(views, series: series, date: day)
                }
            }
        }
        let points = buckets.map { key, val in
            TrendPoint(id: key, series: val.series, date: val.date, totalViews: val.views, videoCount: val.count)
        }.sorted { ($0.date, $0.series) < ($1.date, $1.series) }
        return (points, usePublish)
    }

    var body: some View {
        let summaries = seriesSummaries
        let matchedN = matchedSampleLimit

        VStack(alignment: .leading, spacing: 14) {
            SwissSectionHeader(
                index: "01",
                title: "Traffic by Platform",
                subtitle: matchedN.map { "Top \($0) matched per series" }
            ) {
                SwissUnderlineTabs(
                    items: TrafficChartViewMode.allCases.map { SwissUnderlineTabItem($0, label: $0.rawValue) },
                    selection: $viewMode,
                    compact: true
                )
            }

            // Wrapping control rail + clickable series index
            SwissFlowLayout(horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach(summaries) { summary in
                    seriesLegendButton(summary: summary)
                }

                if tiktokVideos.isEmpty {
                    Button("Scrape TikTok") { onScrapePlatform(.tiktok) }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                }
                if youtubeShortVideos.isEmpty && youtubeLongVideos.isEmpty {
                    Button("Scrape YouTube") { onScrapePlatform(.youtube) }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                }

                HStack(spacing: 6) {
                    ForEach(TrafficFormatScope.allCases) { scope in
                        Button(scope.rawValue) { formatScope = scope }
                            .buttonStyle(SwissOutlineButtonStyle(active: formatScope == scope, compact: true))
                    }
                    Button(matchedN.map { "Top-\($0)" } ?? "Match N") {
                        matchTopN.toggle()
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: matchTopN, compact: true))
                    .help("Compare an equal number of top-performing videos from each series so deeper scrape lists don't skew the median")
                }
            }

            Group {
                if viewMode == .compare {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            SwissUnderlineTabs(
                                items: TrafficCompareMetric.allCases.map { SwissUnderlineTabItem($0, label: $0.rawValue) },
                                selection: $compareMetric,
                                compact: true
                            )
                            Spacer()
                        }
                        compareChartView(summaries: summaries)
                    }
                    .transition(.opacity)
                } else if viewMode == .distribution {
                    distributionChartView(summaries: summaries)
                        .transition(.opacity)
                } else {
                    trendChartView
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: viewMode)
            .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: compareMetric)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isSeriesSelected(_ label: String, platform: Platform) -> Bool {
        guard selectedPlatform == platform else { return false }
        if platform == .youtube {
            switch selectedYouTubeTab {
            case .shorts: return label == "YouTube Shorts"
            case .longForm: return label == "YouTube Long-Form"
            case .all: return true
            }
        }
        return true
    }

    private func selectSeries(_ label: String, platform: Platform) {
        selectedPlatform = platform
        if label == "YouTube Shorts" {
            selectedYouTubeTab = .shorts
        } else if label == "YouTube Long-Form" {
            selectedYouTubeTab = .longForm
        }
    }

    private func seriesLegendButton(summary: TrafficSeriesSummary) -> some View {
        let isSelected = isSeriesSelected(summary.label, platform: summary.platform)
        return Button {
            selectSeries(summary.label, platform: summary.platform)
        } label: {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(summary.tint)
                    .frame(width: 7, height: 7)
                Text(summary.label)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? SwissColor.ink : SwissColor.inkSecondary)
                if summary.totalCount == 0 {
                    Text("0")
                        .font(SwissFont.microTabular)
                        .foregroundStyle(SwissColor.inkTertiary)
                } else {
                    let medText = summary.sampledCount > 0 ? " · \(SwissNumber.compact(summary.medianViews))" : ""
                    Text("\(summary.totalCount)\(medText)")
                        .font(SwissFont.microTabular)
                        .foregroundStyle(SwissColor.inkSecondary)
                }
            }
            .padding(.bottom, 3)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isSelected ? SwissColor.ink : Color.clear)
                    .frame(height: 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SwissLinkButtonStyle())
        .animation(SwissMotion.state, value: isSelected)
        .help("Filter dashboard below to \(summary.label)")
    }

    @ViewBuilder
    private func compareChartView(summaries: [TrafficSeriesSummary]) -> some View {
        let bars = Self.compareBars(summaries, metric: compareMetric)
        let maxVal = bars.map(\.value).max() ?? 0
        let domainMax = compareMetric == .totalSplit
            ? max(maxVal, summaries.map(\.totalViews).max() ?? 0)
            : maxVal
        let chartHeight: CGFloat = formatScope == .allThree ? 126 : 90
        if bars.isEmpty {
            Text(compareMetric == .velocity
                ? "Velocity requires publish timestamps or multiple observation checks over time."
                : "No view counts recorded yet for \"\(term)\". Scrape TikTok or YouTube to populate traffic comparisons.")
                .font(SwissFont.micro)
                .foregroundStyle(SwissColor.inkSecondary)
                .padding(.vertical, 14)
        } else {
            Chart(bars) { item in
                BarMark(
                    x: .value(compareMetric.rawValue, item.value),
                    y: .value("Series", item.series),
                    height: .fixed(14)
                )
                .foregroundStyle(by: .value("Series", compareMetric == .totalSplit ? item.category : item.series))
                .cornerRadius(0)
                .annotation(position: .trailing, alignment: .leading, spacing: 8) {
                    if compareMetric != .totalSplit {
                        HStack(spacing: 4) {
                            Text(SwissNumber.compact(item.value))
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.ink)
                            Text("n=\(item.sampleCount)")
                                .font(SwissFont.kicker.monospacedDigit())
                                .foregroundStyle(SwissColor.inkTertiary)
                        }
                    }
                }
            }
            .chartForegroundStyleScale(
                compareMetric == .totalSplit
                    ? ["Organic": SwissColor.seriesPrimary, "Sponsored / Ad": SwissColor.accent]
                    : [
                        "TikTok": SwissColor.seriesPrimary,
                        "YouTube Shorts": SwissColor.accent,
                        "YouTube Long-Form": SwissColor.seriesSecondary,
                    ]
            )
            .chartXScale(domain: 0...(max(1, domainMax) * (compareMetric == .totalSplit ? 1.12 : 1.24)))
            .chartYAxis {
                AxisMarks(preset: .aligned, position: .leading) { value in
                    AxisValueLabel {
                        if let label = value.as(String.self) {
                            Text(label)
                                .font(SwissFont.microStrong)
                                .foregroundStyle(SwissColor.ink)
                                .padding(.trailing, 8)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(SwissColor.hairline)
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            Text(SwissNumber.compact(num))
                                .font(SwissFont.kicker.monospacedDigit())
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                }
            }
            .chartLegend(compareMetric == .totalSplit ? .visible : .hidden)
            .frame(height: chartHeight)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let plotFrame = proxy.plotFrame else { return }
                            let y = location.y - geo[plotFrame].origin.y
                            if let seriesName: String = proxy.value(atY: y) {
                                selectSeries(seriesName, platform: seriesName.hasPrefix("YouTube") ? .youtube : .tiktok)
                            }
                        }
                }
            }

            if compareMetric == .totalSplit {
                HStack(spacing: 16) {
                    ForEach(summaries) { s in
                        Text("\(s.label)  \(SwissNumber.compact(s.totalViews)) (n=\(s.sampledCount))")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private func distributionChartView(summaries: [TrafficSeriesSummary]) -> some View {
        let points = distributionPoints
        let chartHeight: CGFloat = formatScope == .allThree ? 140 : 104
        if points.isEmpty {
            Text("No videos with view counts yet to plot traffic distribution.")
                .font(SwissFont.micro)
                .foregroundStyle(SwissColor.inkSecondary)
                .padding(.vertical, 14)
        } else {
            let minLog = max(0.0, floor((points.map(\.logViews).min() ?? 2.0)))
            let maxLog = max(minLog + 1.0, ceil((points.map(\.logViews).max() ?? 6.0)))
            let medianMarks: [(series: String, logMed: Double)] = summaries.compactMap { s in
                s.sampledCount > 0 ? (s.label, log10(1 + s.medianViews)) : nil
            }

            Chart {
                ForEach(points) { pt in
                    PointMark(
                        x: .value("Views (log)", pt.logViews),
                        y: .value("Series", pt.series)
                    )
                    .foregroundStyle(by: .value("Type", pt.kind))
                    .symbolSize(pt.kind == "Outlier" ? 68 : 36)
                    .opacity(pt.kind == "Outlier" ? 0.95 : 0.72)
                }
                ForEach(medianMarks, id: \.series) { mark in
                    PointMark(
                        x: .value("Median", mark.logMed),
                        y: .value("Series", mark.series)
                    )
                    .symbol(.diamond)
                    .symbolSize(90)
                    .foregroundStyle(SwissColor.ink)
                }
            }
            .chartForegroundStyleScale([
                "Organic": SwissColor.seriesSecondary,
                "Sponsored / Ad": SwissColor.caution,
                "Outlier": SwissColor.accent,
            ])
            .chartYAxis {
                AxisMarks(preset: .aligned, position: .leading) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(SwissColor.hairlineSubtle)
                    AxisValueLabel {
                        if let label = value.as(String.self) {
                            Text(label)
                                .font(SwissFont.microStrong)
                                .foregroundStyle(SwissColor.ink)
                                .padding(.trailing, 8)
                        }
                    }
                }
            }
            .chartXScale(domain: minLog...maxLog)
            .chartXAxis {
                AxisMarks(values: ([0.0] + stride(from: minLog, through: maxLog, by: 1.0).map { log10(1 + pow(10, $0)) }).filter { (minLog...maxLog).contains($0) }) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(SwissColor.hairline)
                    AxisValueLabel {
                        if let exp = value.as(Double.self) {
                            Text(SwissNumber.compact((pow(10.0, exp) - 1).rounded()))
                                .font(SwissFont.kicker.monospacedDigit())
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                }
            }
            .frame(height: chartHeight)

            Text("Diamond = series median  ·  Red = breakout outlier (≥1.8× peer median)")
                .font(SwissFont.micro)
                .foregroundStyle(SwissColor.inkSecondary)
        }
    }

    @ViewBuilder
    private var trendChartView: some View {
        let data = trendData
        if data.points.isEmpty {
            Text("No videos with view counts yet to plot traffic over time.")
                .font(SwissFont.micro)
                .foregroundStyle(SwissColor.inkSecondary)
                .padding(.vertical, 14)
        } else {
            let uniqueDates = Set(data.points.map(\.date)).count
            Chart(data.points) { pt in
                LineMark(
                    x: .value("Date", pt.date),
                    y: .value("Views", pt.totalViews)
                )
                .foregroundStyle(by: .value("Series", pt.series))
                .lineStyle(StrokeStyle(lineWidth: 1.5))

                PointMark(
                    x: .value("Date", pt.date),
                    y: .value("Views", pt.totalViews)
                )
                .foregroundStyle(by: .value("Series", pt.series))
                .symbolSize(34)
            }
            .chartForegroundStyleScale([
                "TikTok": SwissColor.seriesPrimary,
                "YouTube Shorts": SwissColor.accent,
                "YouTube Long-Form": SwissColor.seriesSecondary,
            ])
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(SwissColor.hairline)
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            Text(SwissNumber.compact(num))
                                .font(SwissFont.kicker.monospacedDigit())
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                }
            }
            .frame(height: 140)

            Text(data.usesPublishDate
                ? "Grouped by video publish month across active series."
                : (uniqueDates <= 1
                    ? "Single observation snapshot — re-scrape later to track traffic momentum over time."
                    : "Grouped by observation check date across active series."))
                .font(SwissFont.micro)
                .foregroundStyle(SwissColor.inkSecondary)
        }
    }
}
