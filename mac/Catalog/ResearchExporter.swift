import AppKit
import Foundation
import UniformTypeIdentifiers

enum ResearchExporter {
    @MainActor
    static func saveText(
        _ content: String,
        defaultFilename: String,
        fileType: UTType
    ) -> String? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [fileType]
        panel.nameFieldStringValue = defaultFilename
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            return url.lastPathComponent
        } catch {
            return nil
        }
    }

    static func csvEscape(_ raw: String) -> String {
        if raw.contains(",") || raw.contains("\"") || raw.rangeOfCharacter(from: .newlines) != nil {
            return "\"\(raw.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return raw
    }

    static func customerQuotes(from videos: [Video]) -> [(author: String?, text: String, likes: Int?)] {
        videos.flatMap(\.usableComments)
            .sorted { ($0.likes ?? -1) > ($1.likes ?? -1) }
            .map { ($0.author, $0.text, $0.likes) }
    }

    static func nicheReportMarkdown(
        term: String,
        platform: Platform,
        sliceLabel: String,
        scopedVideos: [Video],
        topVideos: [Video],
        outliers: [PostKey: PostOutlierSummary],
        hashtags: [(tag: String, count: Int)],
        comments: [(author: String?, text: String, likes: Int?)]
    ) -> String {
        let views = scopedVideos.compactMap(\.views).sorted()
        let medViews = AnalyticsCore.median(views).map(SwissNumber.compact) ?? "—"
        let topViews = views.last.map { SwissNumber.compact($0) } ?? "—"
        let adCount = scopedVideos.filter(\.isLikelyAd).count
        let orgCount = scopedVideos.count - adCount

        var lines: [String] = []
        lines.append("# \(term) — \(sliceLabel) Research Report")
        lines.append("")
        lines.append("- **Platform**: \(platform.displayName)")
        lines.append("- **Videos Analyzed**: \(scopedVideos.count) (\(orgCount) organic, \(adCount) ads)")
        lines.append("- **Breakout Outliers**: \(outliers.count)")
        lines.append("- **Top / Median Views**: \(topViews) / \(medViews)")
        lines.append("")

        if !topVideos.isEmpty {
            lines.append("## Breakout & Top Videos")
            lines.append("")
            lines.append("| # | Creator | Title | Views | Outlier | Like % |")
            lines.append("|---:|---|---|---:|---|---:|")
            for (idx, v) in topVideos.enumerated() {
                let vStr = v.views.map { SwissNumber.compact($0) } ?? "—"
                let outStr = outliers[v.id]?.best?.badgeText ?? "—"
                let likeStr = v.likeRate.map { "\(($0 * 100).formatted(.number.precision(.fractionLength(1))))%" } ?? "—"
                let safeTitle = v.name.replacingOccurrences(of: "|", with: "\\|")
                lines.append("| \(idx + 1) | @\(v.handle) | \(safeTitle) | \(vStr) | \(outStr) | \(likeStr) |")
            }
            lines.append("")
        }

        if !hashtags.isEmpty {
            lines.append("## Top Organic Hashtags")
            lines.append("")
            lines.append(hashtags.map { "`#\($0.tag)` (\($0.count))" }.joined(separator: " · "))
            lines.append("")
        }

        if !comments.isEmpty {
            lines.append("## Voice of Customer Highlights")
            lines.append("")
            for c in comments.prefix(8) {
                let signature = c.author.map { " — *\($0)*" } ?? ""
                lines.append("- \"\(c.text)\"\(signature)")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    static func scorecardCSV(rows: [NicheScorecardRow], format active: ScorecardFormatFilter) -> String {
        func decimal(_ value: Double, digits: Int) -> String {
            value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(digits)))
        }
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
                row.tiktokSlice.medianViews.map { decimal($0.rounded(), digits: 0) } ?? "",
                row.ytShortsSlice.medianViews.map { decimal($0.rounded(), digits: 0) } ?? "",
                row.ytLongSlice.medianViews.map { decimal($0.rounded(), digits: 0) } ?? "",
                "\(s.outlierCount)",
                decimal(s.adPercent * 100, digits: 1),
                s.topCreatorShare.map { decimal($0 * 100, digits: 1) } ?? "",
            ]
            lines.append(cols.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    static func opportunityReportCSV(_ report: OpportunityAnalysisReport) -> String {
        var lines = ["Category,Trigger,Entities,Topic,Creator,Video,Likes,Comment"]
        for match in report.allMatches {
            let row = [
                match.category.rawValue,
                match.matchedTrigger,
                match.mentionedEntities.joined(separator: " | "),
                match.videoTopic ?? "",
                "@\(match.videoHandle)",
                match.videoTitle,
                match.likes.map(String.init) ?? "",
                match.commentText,
            ].map(csvEscape).joined(separator: ",")
            lines.append(row)
        }
        return lines.joined(separator: "\n")
    }

    static func opportunityReportMarkdown(_ report: OpportunityAnalysisReport, scopeLabel: String) -> String {
        var lines: [String] = []
        lines.append("# Opportunity Signals — \(scopeLabel)")
        lines.append("")
        lines.append("- **Source Videos**: \(report.sourceVideoCount)")
        lines.append("- **Processed Comments**: \(report.processedCommentCount) (\(report.ignoredTooShortCount + report.ignoredEmojiOnlyCount) ignored)")
        lines.append("- **Signals**: \(report.frustrations.count) frustrations · \(report.requests.count) requests · \(report.mentions.count) mentions")
        lines.append("")

        if !report.mentionRollup.isEmpty {
            lines.append("## Competitor & Product Mentions")
            lines.append("")
            lines.append("| Product / Handle | Mentions | Frustrations | Requests |")
            lines.append("|---|---:|---:|---:|")
            for item in report.mentionRollup.prefix(15) {
                lines.append("| \(item.displayName) | \(item.mentionCount) | \(item.frustrationCount) | \(item.requestCount) |")
            }
            lines.append("")
        }

        for category in OpportunityCategory.allCases {
            let items = report.matches(for: category)
            guard !items.isEmpty else { continue }
            lines.append("## \(category.rawValue) (\(items.count))")
            lines.append("")
            for m in items.prefix(30) {
                let topicTag = m.videoTopic.map { " [\($0)]" } ?? ""
                lines.append("- `\(m.matchedTrigger)` \"\(m.commentText)\" — *@\(m.videoHandle)*\(topicTag)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
