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
        if raw.contains(",") || raw.contains("\"") || raw.contains("\n") {
            return "\"\(raw.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return raw
    }

    static func nicheReportMarkdown(
        term: String,
        platform: Platform,
        sliceLabel: String,
        scopedVideos: [Video],
        topVideos: [Video],
        outliers: [PostKey: PostOutlierSummary],
        hashtags: [(tag: String, count: Int)],
        comments: [(handle: CreatorHandle, text: String, likes: Int?)]
    ) -> String {
        let views = scopedVideos.compactMap(\.views).sorted()
        let medViews = views.isEmpty ? "—" : SwissNumber.compact(views[views.count / 2])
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
                lines.append("- \"\(c.text)\" — *@\(c.handle)*")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }
}
