import AppKit
import Foundation
import UniformTypeIdentifiers

enum ResearchExporter {
    @MainActor
    static func saveText(
        _ content: () -> String,
        defaultFilename: String,
        fileType: UTType,
        chooseDestination: @MainActor (String, UTType) -> URL? = saveDestination,
        reportError: @MainActor (any Error) -> Void = { NSAlert(error: $0).runModal() }
    ) -> String? {
        guard let url = chooseDestination(defaultFilename, fileType) else { return nil }
        do {
            return try writeText(content(), to: url)
        } catch {
            reportError(error)
            return nil
        }
    }

    static func writeText(_ content: String, to url: URL) throws -> String {
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url.lastPathComponent
    }

    @MainActor
    static func saveDestination(filename: String, fileType: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [fileType]
        panel.nameFieldStringValue = filename
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static let csvDelimiters = CharacterSet(charactersIn: ",\"").union(.newlines)

    static func csvEscape(_ raw: String) -> String {
        if raw.rangeOfCharacter(from: csvDelimiters) != nil {
            return "\"\(raw.replacingOccurrences(of: "\"", with: "\"\"", options: .literal))\""
        }
        return raw
    }

    static func customerQuotes(from videos: [Video]) -> [(author: String?, text: String, likes: Int?)] {
        videos.flatMap(\.usableComments)
            .sorted { ($0.likes ?? -1) > ($1.likes ?? -1) }
            .map { ($0.author, $0.text, $0.likes) }
    }

    private static func inlineText(_ raw: String) -> String {
        var result = ""
        for scalar in raw.replacing(/\R/, with: " ").unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "|": result += "&#124;"
            case "\\": result += "&#92;"
            case "*", "_", "[", "]", "#", "~", "`": result += "\\\(scalar)"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func codeSpan(_ raw: String) -> String {
        let text = raw.replacing(/\R/, with: " ")
        let runs = text.matches(of: /`+/.matchingSemantics(.unicodeScalar))
        guard let longest = runs.lazy.map({ $0.output.utf8.count }).max() else { return "`\(text)`" }
        let fence = String(repeating: "`", count: longest + 1)
        return "\(fence) \(text) \(fence)"
    }

    static func nicheReportMarkdown(
        selection: DashboardVideoSelection,
        scope: SessionDataScope,
        now: Date,
        platform: Platform,
        sliceLabel: String,
        scopedVideos: [Video],
        topVideos: [Video],
        outliers: [PostKey: PostOutlierSummary],
        hashtags: [(tag: String, count: Int)],
        comments: [(author: String?, text: String, likes: Int?)]
    ) -> String {
        let views = scopedVideos.compactMap(\.views)
        let medViews = AnalyticsCore.median(views).map(SwissNumber.compact) ?? "—"
        let topViews = views.max().map { SwissNumber.compact($0) } ?? "—"
        let adCount = scopedVideos.filter(\.isLikelyAd).count
        let orgCount = scopedVideos.count - adCount

        var lines: [String] = []
        lines.append("# \(inlineText(selection.term)) — \(inlineText(sliceLabel)) Research Report")
        lines.append("")
        lines.append("- **Platform**: \(platform.displayName)")
        lines.append("- **Data Source**: \(inlineText(scope.sourceDescription))")
        lines.append("- **Publication Window**: \(selection.recency.rawValue)")
        lines.append("- **Favorites Only**: \(selection.favoritesOnly ? "Yes" : "No")")
        lines.append("- **Sort**: \(inlineText(selection.sort.rawValue))")
        lines.append("- **As Of**: \(now.ISO8601Format(.init(includingFractionalSeconds: true)))")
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
                lines.append("| \(idx + 1) | @\(inlineText(v.handle.rawValue)) | \(inlineText(v.name)) | \(vStr) | \(outStr) | \(likeStr) |")
            }
            lines.append("")
        }

        if !hashtags.isEmpty {
            lines.append("## Top Organic Hashtags")
            lines.append("")
            lines.append(hashtags.map { "\(codeSpan("#" + $0.tag)) (\($0.count))" }.joined(separator: " · "))
            lines.append("")
        }

        if !comments.isEmpty {
            lines.append("## Voice of Customer Highlights")
            lines.append("")
            for c in comments.prefix(8) {
                let signature = c.author.map { " — *\(inlineText($0))*" } ?? ""
                lines.append("- \"\(inlineText(c.text))\"\(signature)")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    static func scorecardCSV(rows: [NicheScorecardRow], format active: ScorecardFormatFilter) -> String {
        func decimal(_ value: Double, digits: ClosedRange<Int>) -> String {
            value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(digits)))
        }
        var lines = [
            "Term,Kept Niche,Format,Opportunity Score,Videos,Unique Creators,TikTok Median,YT Shorts Median,YT Long Median,Breakouts,Ads %,Top Creator Share %,Data Source,Account"
        ]
        for row in rows {
            let s = row.metrics(for: active)
            let source: (kind: String, account: String) = switch row.scope {
            case .anonymous: ("anonymous", "")
            case .allAccounts: ("allAccounts", "")
            case .account(let label): ("account", label)
            }
            let cols: [String] = [
                ResearchExporter.csvEscape(row.term),
                row.isKeptNiche ? "yes" : "no",
                active.rawValue,
                "\(s.opportunityScore)",
                "\(s.videoCount)",
                "\(s.uniqueCreators)",
                row.tiktokSlice.reach?.decimalText ?? "",
                row.ytShortsSlice.reach?.decimalText ?? "",
                row.ytLongSlice.reach?.decimalText ?? "",
                "\(s.outlierCount)",
                s.adPercent.map { decimal($0 * 100, digits: 1...1) } ?? "",
                s.topCreatorShare.map { decimal($0 * 100, digits: 1...1) } ?? "",
                source.kind, csvEscape(source.account),
            ]
            lines.append(cols.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    static func opportunityReportCSV(_ report: OpportunityAnalysisReport) -> String {
        var lines = ["Category,Trigger,Entities,Topic,Creator,Video,Likes,Comment,Comment Author"]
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
                match.author ?? "",
            ].map(csvEscape).joined(separator: ",")
            lines.append(row)
        }
        return lines.joined(separator: "\n")
    }

    static func opportunityReportMarkdown(_ report: OpportunityAnalysisReport, scopeLabel: String) -> String {
        var lines: [String] = []
        lines.append("# Opportunity Signals — \(inlineText(scopeLabel))")
        lines.append("")
        lines.append("- **Source Videos**: \(report.sourceVideoCount)")
        lines.append("- **Processed Comments**: \(report.processedCommentCount) (\(report.ignoredCommentCount) ignored)")
        lines.append("- **Signals**: \(report.frustrations.count) frustrations · \(report.requests.count) requests · \(report.mentions.count) mentions")
        lines.append("")

        if !report.mentionRollup.isEmpty {
            lines.append("## Competitor & Product Mentions")
            lines.append("")
            lines.append("| Product / Handle | Mentions | Frustrations | Requests |")
            lines.append("|---|---:|---:|---:|")
            for item in report.mentionRollup.prefix(15) {
                lines.append("| \(inlineText(item.displayName)) | \(item.mentionCount) | \(item.frustrationCount) | \(item.requestCount) |")
            }
            lines.append("")
        }

        for category in OpportunityCategory.allCases {
            let items = report.matches(for: category)
            guard !items.isEmpty else { continue }
            lines.append("## \(category.rawValue) (\(items.count))")
            lines.append("")
            for m in items.prefix(30) {
                let topicTag = m.videoTopic.map { " [\(inlineText($0))]" } ?? ""
                let author = m.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let byline = author.isEmpty ? "" : " by *\(inlineText(author))*"
                lines.append("- \(codeSpan(m.matchedTrigger)) \"\(inlineText(m.commentText))\"\(byline) on *@\(inlineText(m.videoHandle.rawValue))*\(topicTag)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
