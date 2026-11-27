import Charts
import SwiftUI

private enum TrafficChartViewMode: String, CaseIterable, Identifiable {
    case compare = "Compare"
    case distribution = "Distribution"
    case trend = "Trend"

    var id: String { rawValue }
}

private enum TrafficCompareMetric: String, CaseIterable, Identifiable {
    case median = "Median"
    case totalSplit = "Organic vs Ads"
    case velocity = "Views/Day"
    case ceiling = "Ceiling"

    var id: String { rawValue }
}

private enum TrafficFormatScope: String, CaseIterable, Identifiable {
    case allThree = "3-Way (All)"
    case shortFormOnly = "Shorts vs TikTok"

    var id: String { rawValue }
}

private struct TrafficSeriesSummary: Identifiable {
    let id: String
    let label: String
    let platform: NichePlatformFilter
    let tint: Color
    let totalCount: Int
    let sampledCount: Int
    let medianViews: Double
    let totalViews: Double
    let organicViews: Double
    let sponsoredViews: Double
    let medianVelocity: Double
    let maxViews: Double
    let outlierCount: Int
}

private struct PlatformMetricBar: Identifiable {
    let id: String
    let series: String
    let category: String
    let value: Double
    let sampleCount: Int
}

private struct DistributionPoint: Identifiable {
    let id: String
    let series: String
    let handle: String
    let title: String
    let views: Int
    let logViews: Double
    let kind: String
}

private struct TrendPoint: Identifiable {
    let id: String
    let series: String
    let date: Date
    let totalViews: Double
    let videoCount: Int
}

struct PlatformTrafficChartCard: View {
    let term: String
    let allTermVideos: [Video]
    @Binding var selectedPlatform: NichePlatformFilter
    @Binding var selectedYouTubeTab: YouTubeFormatTab
    let onScrapePlatform: (NichePlatformFilter) -> Void

    @State private var viewMode: TrafficChartViewMode = .compare
    @State private var compareMetric: TrafficCompareMetric = .median
    @State private var formatScope: TrafficFormatScope = .allThree
    @State private var matchTopN = true

    private var tiktokVideos: [Video] { allTermVideos.filter { $0.platform == "tiktok" } }
    private var youtubeShortVideos: [Video] { allTermVideos.filter { $0.platform == "youtube" && $0.isYouTubeShort } }
    private var youtubeLongVideos: [Video] { allTermVideos.filter { $0.platform == "youtube" && !$0.isYouTubeShort } }

    private var activeSeriesBuckets: [(label: String, platform: NichePlatformFilter, tint: Color, videos: [Video])] {
        switch formatScope {
        case .shortFormOnly:
            return [
                ("TikTok", .tiktok, .cyan, tiktokVideos),
                ("YouTube Shorts", .youtube, .pink, youtubeShortVideos),
            ]
        case .allThree:
            return [
                ("TikTok", .tiktok, .cyan, tiktokVideos),
                ("YouTube Shorts", .youtube, .pink, youtubeShortVideos),
                ("YouTube Long-Form", .youtube, .red, youtubeLongVideos),
            ]
        }
    }

    private var matchedSampleLimit: Int? {
        guard matchTopN else { return nil }
        let nonEmptyViewCounts = activeSeriesBuckets.map { bucket in
            bucket.videos.filter { ($0.views ?? 0) > 0 }.count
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

    private func medianInt(_ values: [Int]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return Double(sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return Double(sorted[mid])
    }

    private func medianDouble(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }

    private var seriesSummaries: [TrafficSeriesSummary] {
        let limit = matchedSampleLimit
        return activeSeriesBuckets.map { bucket in
            let slice = sampledVideos(from: bucket.videos, limit: limit)
            let views = slice.compactMap(\.views).filter { $0 > 0 }
            let organicViews = slice.filter { !$0.isLikelyAd }.compactMap(\.views).filter { $0 > 0 }.reduce(0, +)
            let sponsoredViews = slice.filter(\.isLikelyAd).compactMap(\.views).filter { $0 > 0 }.reduce(0, +)
            let velocities = slice.compactMap(\.viewsPerDay)
            let outliers = CohortOutlierDetector.detect(in: slice.map {
                OutlierMetricItem(id: $0.id, views: $0.views, likes: $0.likes, comments: $0.comments, shares: $0.shares)
            })
            return TrafficSeriesSummary(
                id: bucket.label,
                label: bucket.label,
                platform: bucket.platform,
                tint: bucket.tint,
                totalCount: bucket.videos.count,
                sampledCount: views.count,
                medianViews: medianInt(views),
                totalViews: Double(views.reduce(0, +)),
                organicViews: Double(organicViews),
                sponsoredViews: Double(sponsoredViews),
                medianVelocity: medianDouble(velocities),
                maxViews: Double(views.max() ?? 0),
                outlierCount: outliers.count
            )
        }
    }

    private var compareBars: [PlatformMetricBar] {
        let summaries = seriesSummaries
        switch compareMetric {
        case .median:
            return summaries.map {
                PlatformMetricBar(id: "\($0.id)-med", series: $0.label, category: "Median", value: $0.medianViews, sampleCount: $0.sampledCount)
            }
        case .totalSplit:
            return summaries.flatMap { s in
                [
                    PlatformMetricBar(id: "\(s.id)-org", series: s.label, category: "Organic", value: s.organicViews, sampleCount: s.sampledCount),
                    PlatformMetricBar(id: "\(s.id)-ad", series: s.label, category: "Sponsored / Ad", value: s.sponsoredViews, sampleCount: s.sampledCount),
                ]
            }
        case .velocity:
            return summaries.map {
                PlatformMetricBar(id: "\($0.id)-vel", series: $0.label, category: "Views/Day", value: $0.medianVelocity, sampleCount: $0.sampledCount)
            }
        case .ceiling:
            return summaries.map {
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
                OutlierMetricItem(id: $0.id, views: $0.views, likes: $0.likes, comments: $0.comments, shares: $0.shares)
            })
            for video in slice {
                guard let views = video.views, views > 0 else { continue }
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
                    logViews: log10(Double(views)),
                    kind: kind
                ))
            }
        }
        return points
    }

    private var trendData: (points: [TrendPoint], usesPublishDate: Bool) {
        let limit = matchedSampleLimit
        let activePairs: [(series: String, video: Video)] = activeSeriesBuckets.flatMap { bucket in
            sampledVideos(from: bucket.videos, limit: limit).map { (bucket.label, $0) }
        }
        let withPublish = activePairs.filter { $0.video.publishedAt != nil && ($0.video.views ?? 0) > 0 }
        let usePublish = withPublish.count >= 3
        let source = usePublish ? withPublish : activePairs.filter { ($0.video.views ?? 0) > 0 }
        guard !source.isEmpty else { return ([], usePublish) }

        let cal = Calendar.current
        var buckets: [String: (series: String, date: Date, views: Double, count: Int)] = [:]
        for item in source {
            let rawDate = Date(timeIntervalSince1970: usePublish ? (item.video.publishedAt ?? item.video.checkedAt) : item.video.checkedAt)
            let comps: DateComponents = usePublish
                ? cal.dateComponents([.year, .month], from: rawDate)
                : cal.dateComponents([.year, .month, .day], from: rawDate)
            let bucketDate = cal.date(from: comps) ?? rawDate
            let key = "\(item.series):\(Int(bucketDate.timeIntervalSince1970))"
            var entry = buckets[key] ?? (series: item.series, date: bucketDate, views: 0, count: 0)
            entry.views += Double(item.video.views ?? 0)
            entry.count += 1
            buckets[key] = entry
        }
        let points = buckets.map { key, val in
            TrendPoint(id: key, series: val.series, date: val.date, totalViews: val.views, videoCount: val.count)
        }.sorted { $0.date < $1.date }
        return (points, usePublish)
    }

    var body: some View {
        let summaries = seriesSummaries
        let matchedN = matchedSampleLimit

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("Traffic by Platform", systemImage: "chart.bar.xaxis")
                    .font(.headline)

                Picker("Scope", selection: $formatScope) {
                    ForEach(TrafficFormatScope.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)

                Toggle(
                    matchedN.map { "Match Top-\($0)" } ?? "Match Top-N",
                    isOn: $matchTopN
                )
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Compare an equal number of top-performing videos from each series so deeper scrape lists don't skew the median")

                Spacer()

                Picker("View", selection: $viewMode) {
                    ForEach(TrafficChartViewMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
            }

            // Clickable series confidence pills
            HStack(spacing: 8) {
                ForEach(summaries) { summary in
                    seriesConfidencePill(summary: summary)
                }
                if tiktokVideos.isEmpty {
                    Button("Scrape TikTok", systemImage: "arrow.down.doc") {
                        onScrapePlatform(.tiktok)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                if youtubeShortVideos.isEmpty && youtubeLongVideos.isEmpty {
                    Button("Scrape YouTube", systemImage: "arrow.down.doc") {
                        onScrapePlatform(.youtube)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                Spacer()
            }

            if let matchedN {
                Text("Apples-to-apples mode: comparing the top \(matchedN) videos by views from each active series.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if viewMode == .compare {
                HStack {
                    Picker("Metric", selection: $compareMetric) {
                        ForEach(TrafficCompareMetric.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                    Spacer()
                }
                compareChartView(summaries: summaries)
            } else if viewMode == .distribution {
                distributionChartView(summaries: summaries)
            } else {
                trendChartView
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func isSeriesSelected(_ label: String, platform: NichePlatformFilter) -> Bool {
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

    private func selectSeries(_ label: String, platform: NichePlatformFilter) {
        selectedPlatform = platform
        if label == "YouTube Shorts" {
            selectedYouTubeTab = .shorts
        } else if label == "YouTube Long-Form" {
            selectedYouTubeTab = .longForm
        }
    }

    private func seriesConfidencePill(summary: TrafficSeriesSummary) -> some View {
        let isSelected = isSeriesSelected(summary.label, platform: summary.platform)
        return Button {
            selectSeries(summary.label, platform: summary.platform)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(summary.tint).frame(width: 8, height: 8)
                Text(summary.label).font(.caption.weight(.semibold))
                if summary.totalCount == 0 {
                    Text("0 saved").font(.caption2).foregroundStyle(.secondary)
                } else {
                    let medText = summary.sampledCount > 0 ? " · med \(formatCompact(summary.medianViews))" : ""
                    Text("\(summary.totalCount)\(medText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(isSelected ? summary.tint.opacity(0.18) : Color.secondary.opacity(0.1), in: Capsule())
            .overlay {
                Capsule().strokeBorder(isSelected ? summary.tint : Color.clear, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .help("Click to filter dashboard below to \(summary.label)")
    }

    @ViewBuilder
    private func compareChartView(summaries: [TrafficSeriesSummary]) -> some View {
        let bars = compareBars
        let maxVal = bars.map(\.value).max() ?? 0
        let domainMax = compareMetric == .totalSplit
            ? max(maxVal, summaries.map(\.totalViews).max() ?? 0)
            : maxVal
        let chartHeight: CGFloat = formatScope == .allThree ? 148 : 108
        if domainMax <= 0 {
            Text(compareMetric == .velocity
                ? "Velocity requires publish timestamps or multiple observation checks over time. Re-scrape this topic later or switch to Median."
                : "No view counts recorded yet for \"\(term)\" in this view. Scrape videos on TikTok or YouTube to populate traffic comparisons.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 18)
        } else {
            Chart(bars) { item in
                BarMark(
                    x: .value(compareMetric.rawValue, item.value),
                    y: .value("Series", item.series),
                    height: .fixed(22)
                )
                .foregroundStyle(by: .value("Series", compareMetric == .totalSplit ? item.category : item.series))
                .cornerRadius(6)
                .annotation(position: .trailing, alignment: .leading, spacing: 8) {
                    if compareMetric != .totalSplit && item.value > 0 {
                        Text("\(formatCompact(item.value)) (n=\(item.sampleCount))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .chartForegroundStyleScale(
                compareMetric == .totalSplit
                    ? ["Organic": Color.green, "Sponsored / Ad": Color.orange]
                    : ["TikTok": Color.cyan, "YouTube Shorts": Color.pink, "YouTube Long-Form": Color.red]
            )
            .chartXScale(domain: 0...(domainMax * (compareMetric == .totalSplit ? 1.12 : 1.22)))
            .chartYAxis {
                AxisMarks(preset: .aligned, position: .leading) { value in
                    AxisValueLabel {
                        if let label = value.as(String.self) {
                            Text(label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.trailing, 6)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(.secondary.opacity(0.35))
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            Text(formatCompact(num))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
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
                HStack(spacing: 14) {
                    ForEach(summaries) { s in
                        Text("\(s.label): \(formatCompact(s.totalViews)) (n=\(s.sampledCount))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private func distributionChartView(summaries: [TrafficSeriesSummary]) -> some View {
        let points = distributionPoints
        let chartHeight: CGFloat = formatScope == .allThree ? 156 : 116
        if points.isEmpty {
            Text("No videos with view counts yet to plot traffic distribution.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 18)
        } else {
            let minLog = max(1.0, floor((points.map(\.logViews).min() ?? 2.0)))
            let maxLog = max(minLog + 1.0, ceil((points.map(\.logViews).max() ?? 6.0)))
            let medianMarks: [(series: String, logMed: Double)] = summaries.compactMap { s in
                s.medianViews > 0 ? (s.label, log10(s.medianViews)) : nil
            }

            Chart {
                ForEach(points) { pt in
                    PointMark(
                        x: .value("Views (log)", pt.logViews),
                        y: .value("Series", pt.series)
                    )
                    .foregroundStyle(by: .value("Type", pt.kind))
                    .symbolSize(pt.kind == "Outlier" ? 72 : 42)
                    .opacity(0.85)
                }
                ForEach(medianMarks, id: \.series) { mark in
                    PointMark(
                        x: .value("Median", mark.logMed),
                        y: .value("Series", mark.series)
                    )
                    .symbol(.diamond)
                    .symbolSize(95)
                    .foregroundStyle(.primary)
                }
            }
            .chartForegroundStyleScale([
                "Organic": Color.green,
                "Sponsored / Ad": Color.orange,
                "Outlier": Color.purple,
            ])
            .chartYAxis {
                AxisMarks(preset: .aligned, position: .leading) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(.secondary.opacity(0.18))
                    AxisValueLabel {
                        if let label = value.as(String.self) {
                            Text(label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.trailing, 6)
                        }
                    }
                }
            }
            .chartXScale(domain: minLog...maxLog)
            .chartXAxis {
                AxisMarks(values: Array(stride(from: minLog, through: maxLog, by: 1.0))) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(.secondary.opacity(0.35))
                    AxisValueLabel {
                        if let exp = value.as(Double.self) {
                            Text(formatCompact(pow(10.0, exp)))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(height: chartHeight)

            HStack(spacing: 12) {
                Label("Diamond = series median · Purple = breakout outlier (≥1.8× peer median)", systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    @ViewBuilder
    private var trendChartView: some View {
        let data = trendData
        if data.points.isEmpty {
            Text("No videos with view counts yet to plot traffic over time.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 18)
        } else {
            let uniqueDates = Set(data.points.map(\.date)).count
            Chart(data.points) { pt in
                LineMark(
                    x: .value("Date", pt.date),
                    y: .value("Views", pt.totalViews)
                )
                .foregroundStyle(by: .value("Series", pt.series))
                .interpolationMethod(.catmullRom)

                PointMark(
                    x: .value("Date", pt.date),
                    y: .value("Views", pt.totalViews)
                )
                .foregroundStyle(by: .value("Series", pt.series))
                .symbolSize(48)
            }
            .chartForegroundStyleScale([
                "TikTok": Color.cyan,
                "YouTube Shorts": Color.pink,
                "YouTube Long-Form": Color.red,
            ])
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            Text(formatCompact(num)).font(.caption2)
                        }
                    }
                }
            }
            .frame(height: 150)

            HStack {
                Text(data.usesPublishDate
                    ? "Grouped by video publish month across active series."
                    : (uniqueDates <= 1
                        ? "Showing single observation snapshot — re-scrape this topic on future days to track traffic momentum over time."
                        : "Grouped by observation check date across active series."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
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
