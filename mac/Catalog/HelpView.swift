import AppKit
import SwiftUI

enum HelpPageTab: String, CaseIterable, Identifiable {
    case metrics = "How Metrics Are Calculated"
    case howItWorks = "How It Works"
    case analytics = "Analytics & Scoring"

    var id: String { rawValue }
}

struct HelpView: View {
    let mediaFolder: String?
    var initialTab: HelpPageTab = .howItWorks

    @State private var selectedTab: HelpPageTab

    init(mediaFolder: String?, initialTab: HelpPageTab = .howItWorks) {
        self.mediaFolder = mediaFolder
        self.initialTab = initialTab
        self._selectedTab = State(initialValue: initialTab)
    }

    private var databaseURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "SMAnalysis/creators.sqlite3")
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Application Support/SMAnalysis/creators.sqlite3")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ForEach(HelpPageTab.allCases) { tab in
                    Button(tab.rawValue) {
                        selectedTab = tab
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: selectedTab == tab, compact: true))
                }
                Spacer()
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 12)

            SwissHairline()

            switch selectedTab {
            case .metrics:
                metricsContent
            case .howItWorks:
                howItWorksContent
            case .analytics:
                AnalyticsHelpView()
            }
        }
        .background(SwissColor.canvas)
        .navigationTitle("Help")
    }

    private var metricsContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    SwissKicker("HELP · METRICS REFERENCE")
                    Text("How Metrics Are Calculated")
                        .font(SwissFont.displayTitle)
                        .tracking(-0.5)
                        .foregroundStyle(SwissColor.ink)
                    Text("Exact formulas and rules behind Velocity, Outlier Multipliers, Punching Above Weight, Opportunity Scores, Momentum Deltas, and Top-50 / Top-100 ranking windows.")
                        .font(SwissFont.body)
                        .foregroundStyle(SwissColor.inkSecondary)
                }

                helpCard(
                    title: "1. Velocity (Views / Day)",
                    icon: "speedometer",
                    tint: .teal
                ) {
                    bullet("Primary Formula (when Posted date is known)", "views ÷ max(1.0, (current time − posted date) ÷ 86,400).")
                    bullet("1-Day Minimum Clamp", "Age in days is clamped to at least 1.0 day so a brand-new video posted 2 hours ago does not divide by 0.08 and inflate velocity 12× above its actual views.")
                    bullet("Worked Example", "16,337,303 views posted 28 Feb 2023 (~1,369 days ago) → 16,337,303 ÷ 1,369 ≈ 11.9K/day.")
                    bullet("Fallback Formula (when Posted date is missing)", "If a video has no publish timestamp yet, velocity falls back to multi-observation growth: max(0, latest views − first observed views) ÷ elapsed days between first and latest scrape (requires at least 1 hour between checks). If neither is available, velocity displays as —.")
                }

                helpCard(
                    title: "2. Outlier Multiplier (Breakout Signal)",
                    icon: "flame.fill",
                    tint: .orange
                ) {
                    bullet("Cohort Baseline", "Videos are grouped strictly within the active platform, format (TikTok, YouTube Shorts, or YouTube Long-Form), and Recency window so formats never distort each other.")
                    bullet("Breakout Threshold", "Each video's views, likes, comments, and shares are compared against the cohort median and Tukey IQR fence. Posts reaching ≥1.8× above the peer median receive a Breakout multiplier badge (e.g. 4.2× views).")
                }

                helpCard(
                    title: "3. Views ÷ Followers (Punching Above Weight)",
                    icon: "bolt.fill",
                    tint: .yellow
                ) {
                    bullet("Formula", "video views ÷ creator follower or subscriber count.")
                    bullet("Threshold (≥5×)", "Videos earning at least 5× their creator's audience receive an amber ⚡️ badge (e.g. 18.4× fol), highlighting replicable hooks and high-leverage small UGC creators.")
                }

                helpCard(
                    title: "4. Standard vs. Weighted Engagement Rate, Like Rate & Share Rate",
                    icon: "hand.thumbsup",
                    tint: .green
                ) {
                    bullet("Standard Engagement Rate (Rising Feed & Inspector)", "(likes + comments + shares) ÷ views × 100%. Treats every interaction equally (1×) and counts missing comments/shares as 0 so YouTube rows with likes + views still compute cleanly; ≥5.0% highlights in green in Rising Feed.")
                    bullet("Weighted Engagement Rate (Video Inspector)", "(likes + 3×comments + 5×shares) ÷ views × 100%. Gives comments 3× weight (active viewer discussion) and shares 5× weight (strongest viral distribution signal), while still treating missing comments/shares as 0.")
                    bullet("Key Difference Between Both Formulas", "Standard Engagement Rate measures overall interaction volume per viewer (and stays consistent even when only likes are available). Weighted Engagement Rate separates passive double-tap likes from high-intent discussion and sharing—so two videos with identical 5.0% standard engagement will diverge sharply when one sparks heavy comments or shares (for example, 100K views with 4,000 likes, 500 comments, and 500 shares has 5.0% standard engagement vs. 8.0% weighted engagement). When comments and shares are unavailable, both formulas produce the exact same percentage.")
                    bullet("Like Rate", "likes ÷ views. Organic (non-ad) videos with a like rate ≥3.0% are tagged as HIT.")
                    bullet("Share Rate", "shares ÷ views. Useful for spotting save/send-worthy educational or relatable hooks.")
                }

                helpCard(
                    title: "5. Opportunity Score (0–100) & Creator Concentration",
                    icon: "tablecells",
                    tint: .blue
                ) {
                    bullet("Median Reach (45 pts)", "Log-scaled median views on the niche's strongest format so a single viral anomaly does not skew the score.")
                    bullet("Creator Openness (25 pts)", "1 − Top-1 creator's share of total topic views. Higher openness means the niche is not controlled by a single mega-channel.")
                    bullet("Breakout Rate (15 pts)", "Share of videos outperforming their cohort median by ≥1.8×.")
                    bullet("Commercial Intent (15 pts)", "Share of sponsored or likely-ad posts, signaling active competitor spend and proven buyer intent.")
                    bullet("Creator Concentration", "Top-1 creator views ÷ total topic views: Open (<35%), Moderate (35–65%), or Dominated (>65%).")
                }

                helpCard(
                    title: "6. Momentum Delta (+Views / +%)",
                    icon: "chart.line.uptrend.xyaxis",
                    tint: .mint
                ) {
                    bullet("Snapshot Delta", "Subtract the earlier view count from the later one. A percentage is available when the earlier count is above zero.")
                    bullet("Where It Appears", "Rising Feed shows gains since the previous measurement. Batch Refresh compares counts before and after the run. Each video’s View History shows the net change across the displayed measurements.")
                }

                helpCard(
                    title: "7. Top-50 / Top-100 Windows, Days Seen & Favorites",
                    icon: "list.number",
                    tint: .purple
                ) {
                    bullet("3 Separate Windows", "TikTok, YouTube Shorts, and YouTube Long-Form each track their own Top 100 scrapes and display their own Top 50 window.")
                    bullet("Days Seen & Rank Movement", "Counts distinct days a video has been observed in that window and plots its rank history (#1 at top to #50/#100 below) with rank delta (↑ / ↓).")
                    bullet("#51–100 Background Tracking", "Videos that drop out of Top 50 but remain in Top 100 are hidden from the Top 50 list while their stats and rank history continue updating in SQLite.")
                    bullet("Drop-Out Pruning & Frozen Favorites", "Non-favorited videos that drop out of Top 100 are pruned from SQLite automatically. Favorited videos are kept permanently in a frozen state (no stat updates) unless they reappear in Top 50.")
                }
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var howItWorksContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    SwissKicker("DOCUMENTATION")
                    Text("How SM Analysis Works")
                        .font(SwissFont.displayTitle)
                        .tracking(-0.5)
                        .foregroundStyle(SwissColor.ink)
                    Text("Your local-first marketing research workspace for discovering organic breakouts, analyzing competitor ads, tracking creators selectively, and turning winners into UGC creative briefs.")
                        .font(SwissFont.body)
                        .foregroundStyle(SwissColor.inkSecondary)
                    HStack(spacing: 10) {
                        Button("How Metrics Are Calculated →") {
                            selectedTab = .metrics
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        Button("Analytics & Scoring →") {
                            selectedTab = .analytics
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    }
                    .padding(.top, 4)
                }

                helpCard(
                    title: "1. End-to-End Marketing Workflow",
                    icon: "arrow.triangle.branch",
                    tint: .blue
                ) {
                    bullet("Discover", "Use Own DB in Niche Explorer for TikTok and YouTube searches. Alexandria searches the Oriane TikTok index. Saved terms appear under Search terms in the sidebar.")
                    bullet("Evaluate & Compare Niches", "Click any Search term to open its Research Dashboard (3-way Traffic chart, YouTube Short-Form vs. Long-Form tabs, Recency & Views/Day, Hook & Title Pattern Breakdown, Breakout Videos, and Top Creators). Click Keep as Niche to promote winners, Archive to tuck old terms away, or open Niche → Compare Niches to score all topics side-by-side across TikTok, YT Shorts, and YT Long-Form.")
                    bullet("Spot Breakouts & Small-Creator Wins", "Toggle Outliers, sort by Views / Day with 30d/90d Recency, or click Fetch followers and sort by Views ÷ Followers (⚡️ Punching Above Weight) to find hooks that work even without a huge audience.")
                    bullet("Track Momentum Over Time", "Click Refresh All in the toolbar or Compare Niches to record fresh snapshots across your saved niches and tracked creators—revealing Accelerating Videos (+views / +%) and powering Trend & Ad Velocity charts.")
                    bullet("Track Selectively", "Use the Track menu on any creator to follow Content only, Ads only, Content + Ads, or Stop tracking—without auto-cluttering your sidebar.")
                    bullet("Deconstruct & Mine VoC", "Download winning ads into Ad Explorer, run 0–3s OCR + transcription + AI deconstruction, and mine comments for buyer objections and verbatim hook phrases.")
                    bullet("Brief Your Team", "Click Generate Brief on any Dashboard, Niche Explorer, or Ad Explorer to open an instant Markdown brief (with YouTube Long-Form, Shorts, or Combined options) enhanced on-device with Apple Intelligence. See Help → Analytics & Scoring for full metric formulas.")
                }

                helpCard(
                    title: "2. Niche Explorer: Winning Videos vs. Platform Search",
                    icon: "sparkles.rectangle.stack",
                    tint: .purple
                ) {
                    bullet("Platform-First Filtering", "TikTok and YouTube are always separated so engagement scales, search syntax, and creator cohorts stay comparable.")
                    bullet("From Winning Videos (Default Top 10)", "Groups the scraped topic videos by creator and ranks the Top 10 by Outlier multiplier, total views, and video count. This shows who is actually winning attention in the topic.")
                    bullet("Platform Search (Channels / Users Tab)", "Shows the Top 10 channels returned by YouTube's Channels tab or TikTok's Users tab. Because social networks often boost ad-spending or brand-named accounts, each row is cross-referenced against the winning videos—showing an orange \"0 in top videos\" badge when a promoted channel has no top-performing videos for that search.")
                    bullet("Click-to-Filter", "Click any @handle in the Top 10 (or any #hashtag) to filter the video feed below to that creator or tag.")
                }

                helpCard(
                    title: "3. Dashboards, Niche Scorecard & Batch Refresh",
                    icon: "chart.bar.doc.horizontal",
                    tint: .cyan
                ) {
                    bullet("Research & Niche Dashboards", "Every saved search term has a dedicated dashboard featuring the 3-way Traffic by Platform chart (TikTok vs. YouTube Shorts vs. YouTube Long-Form with Match Top-N), YouTube Short-Form vs. Long-Form tabs, Recency (All time / 90d / 30d), Hook & Title Pattern Breakdown, Breakout Videos, and Top 10 Creators.")
                    bullet("Compare Niches (Niche Scorecard)", "Open Niche → Compare Niches in the sidebar to rank all kept niches or search terms by Opportunity Score (0–100), median reach, breakout count, commercial intent (Ads %), and Creator Concentration—independently across All, TikTok, YT Shorts, and YT Long-Form tabs.")
                    bullet("Keep, Archive, Restore & Delete", "Promote winning search terms into the Niche section with Keep as Niche, tuck inactive topics into Archive (with one-click Restore), or permanently Delete a topic along with its saved local media.")
                    bullet("One-Click Batch Refresh", "Click Refresh All in the toolbar or Compare Niches to scrape fresh TikTok/YouTube snapshots and tracked-creator follower counts in one batch, complete with a live Momentum Delta report of Accelerating Videos.")
                }

                helpCard(
                    title: "4. Outliers, Punching Above Weight & Hook Patterns",
                    icon: "flame.fill",
                    tint: .orange
                ) {
                    bullet("Cohort Outliers (Purple Flame)", "Within the active platform, format, and Recency slice, SM Analysis compares each post's views, likes, comments, and shares against the cohort median and Tukey IQR fence. Posts breaking out ≥1.8× above the peer median receive a purple flame badge.")
                    bullet("Punching Above Weight (Amber ⚡️ Views ÷ Followers)", "Click Fetch followers on any dashboard to pull creator subscriber/follower counts into SQLite. Videos earning ≥5× their creator's audience receive an amber ⚡️ badge—surfacing replicable hooks and high-leverage small UGC creators.")
                    bullet("Hook & Title Pattern Breakdown", "Clusters the top 25 videos in the active format into 6 concrete buckets (Mistake / Myth-Bust, Listicle / Numbered, How-To / Tutorial, POV / Relatable, Song / Challenge, Demo / General) with median views per pattern and optional on-device AI refinement.")
                }

                helpCard(
                    title: "5. Research Sessions (Anonymous vs. Logged-In)",
                    icon: "person.badge.shield.checkmark",
                    tint: .teal
                ) {
                    bullet("Why Sessions Matter", "TikTok and YouTube personalize search results and ads based on the logged-in account's history. Anonymous mode gives you a clean, unpersonalized baseline; Logged-in profiles let you see targeted ads and niche-warmed feeds.")
                    bullet("Switching & Comparing", "Pick Anonymous or a saved cookie profile in the Session menu before scraping. Every scraped suggestion, creator, and video is tagged with its session mode, so you can use the Lens picker (All, Anonymous, Logged in) to compare what each view returned.")
                }

                helpCard(
                    title: "6. Granular Creator Tracking & UGC Outreach CRM",
                    icon: "person.2.badge.gearshape",
                    tint: .green
                ) {
                    bullet("No Auto-Pollution", "Scraping videos in Niche Explorer saves the videos to SQLite without adding those creators to your Tracked creators sidebar.")
                    bullet("Any Combination of Content & Ads", "Click the Track button on any Top 10 row, video card, Ad Inspector, or Creator header to independently toggle Track Content, Track Ads, Track Content + Ads, or Stop tracking.")
                    bullet("Cross-Platform Linking & CRM", "Select any tracked creator in the sidebar to link their TikTok and YouTube handles under one profile, compare median views side-by-side, and track UGC outreach stages (Prospect → Contacted → Negotiating → Active UGC → Passed) with notes.")
                }

                helpCard(
                    title: "7. Ad Explorer: Velocity, Deconstruction, VoC & Briefs",
                    icon: "megaphone",
                    tint: .pink
                ) {
                    bullet("Ad Velocity & Longevity", "Re-checking ads over time automatically computes Days active and Velocity (views/day), helping you separate evergreen winning spenders from short-lived tests.")
                    bullet("Competitor Brand & Format Tagging", "Tag any ad with Competitor brand / app, Creative format, Hook type, and CTA text in the Ad Inspector, then filter the grid by Brand or Format.")
                    bullet("Swipe File Deconstruction (OCR + AI)", "For downloaded ads, click Deconstruct (OCR + AI) to read opening text, transcribe speech on device, and analyze the hook, angle, and call to action. New analyses report whether the word “app” appeared in text or speech during the first three seconds. Results are saved in the catalog and copied to the linked lesson when available.")
                    bullet("Comment Mining & VoC", "Click Mine VoC to scrape comments via Firecrawl Local and extract buyer Objections, Feature requests, and Verbatim hook phrases.")
                    bullet("Format-Aware Creative Briefs", "Click Generate Brief on any Dashboard, Niche Explorer, or Ad Explorer to open an instant Markdown brief (with YouTube Long-Form, Shorts, and Combined formats) enhanced on-device with Apple Intelligence and ready to copy or export as .md.")
                }

                helpCard(
                    title: "8. Local Data & Media Storage",
                    icon: "externaldrive",
                    tint: .secondary
                ) {
                    bullet("SQLite Catalog Database", databaseURL.path)
                    bullet(
                        "Media Folder Structure",
                        (mediaFolder ?? "<media-folder>") + "/<search_term>/<creator>/<platform>/{Content,Ads,hashtags.json}"
                    )
                    HStack(spacing: 10) {
                        Button("Reveal Database in Finder", systemImage: "folder") {
                            if FileManager.default.fileExists(atPath: databaseURL.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([databaseURL])
                            } else {
                                NSWorkspace.shared.open(databaseURL.deletingLastPathComponent())
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if let mediaFolder, FileManager.default.fileExists(atPath: mediaFolder) {
                            Button("Reveal Media Folder", systemImage: "film.stack") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: mediaFolder, isDirectory: true))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(SwissColor.canvas)
        .navigationTitle("How It Works")
    }

    private func helpCard<Content: View>(
        title: String,
        icon: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissHairline()
            Text(title.uppercased())
                .font(SwissFont.kicker)
                .tracking(1.1)
                .foregroundStyle(SwissColor.ink)
            VStack(alignment: .leading, spacing: 7) {
                content()
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bullet(_ lead: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("—")
                .foregroundStyle(SwissColor.inkTertiary)
            Text("\(Text("\(lead): ").fontWeight(.semibold).foregroundStyle(SwissColor.ink))\(Text(body).foregroundStyle(SwissColor.inkSecondary))")
                .font(SwissFont.body)
                .textSelection(.enabled)
        }
    }
}

struct AnalyticsHelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    SwissKicker("METHODOLOGY")
                    Text("Analytics, Scoring & Niche Scorecard")
                        .font(SwissFont.displayTitle)
                        .tracking(-0.5)
                        .foregroundStyle(SwissColor.ink)
                    Text("How SM Analysis calculates Opportunity Scores, Creator Concentration, Recency & Velocity, 3-Way Platform Traffic, and Format-Isolated Breakouts.")
                        .font(SwissFont.body)
                        .foregroundStyle(SwissColor.inkSecondary)
                }

                card(
                    title: "1. Niche Scorecard & Opportunity Score (0–100)",
                    icon: "tablecells",
                    tint: .blue
                ) {
                    bullet("Median Reach (45 pts)", "Log-scaled median views on the niche's strongest platform/format (TikTok, YouTube Shorts, or YouTube Long-Form). Using the median prevents one viral anomaly from distorting the entire niche.")
                    bullet("Creator Openness (25 pts)", "Scores how evenly views are distributed across creators (1 − Top-1 creator share). Higher openness means you are not fighting a single entrenched monopoly.")
                    bullet("Breakout Rate (15 pts)", "Percentage of videos outperforming their cohort's peer median by ≥1.8×. Signals repeatable algorithm upside for strong hooks.")
                    bullet("Commercial Intent (15 pts)", "Percentage of sponsored or likely-ad posts in the niche. Higher ad density signals proven buyer intent and active competitor spend.")
                    bullet("4 Format Tabs (All · TikTok · YT Shorts · YT Long-Form)", "Switch to TikTok, YT Shorts, or YT Long-Form to calculate Opportunity Score, Median Views, Top Video, Breakouts, Ads %, unique creator count, and Creator Concentration strictly within that platform/format.")
                    bullet("Per-Format Badges & Creator Counts", "In the All tab, each median cell displays n=videos · Xc (unique creators in that exact format), and each row shows separate TT, Shorts, and Long opportunity score badges.")
                    bullet("Score Badges", "Green (65–100) = strong opportunity, Blue (40–64) = solid / selective, Gray (<40) = early, sparse, or heavily concentrated.")
                }

                card(
                    title: "2. Creator Concentration (Is the Niche Winnable?)",
                    icon: "person.3.fill",
                    tint: .green
                ) {
                    bullet("How It's Calculated", "Measures what percentage of total recorded topic views is owned by the #1 creator in that niche.")
                    bullet("Open (<35% · Green)", "Fragmented landscape where many different creators win views—best target for new accounts and UGC campaigns.")
                    bullet("Moderate (35–65% · Orange)", "A few established leaders hold meaningful share, but differentiated hooks and formats can still break through.")
                    bullet("Dominated (>65% · Red)", "One mega-channel or legacy video owns most of the traffic (for example, a multi-year nursery rhyme or official brand channel). Look at the 30d/90d Recency filter to check if newer creators are breaking in.")
                }

                card(
                    title: "3. Recency Filter & Age-Normalized Velocity (Views / Day)",
                    icon: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                    tint: .teal
                ) {
                    bullet("Why Raw Views Mislead", "A 6-year-old video with 300M views will always sit at #1 by total views even if the algorithm stopped pushing it years ago.")
                    bullet("Recency Windows (All time · 90d · 30d)", "Filters KPIs, peer medians, Breakout Videos, and Top Creators strictly to videos published within the selected window so you see what is winning right now.")
                    bullet("Views / Day Velocity", "Age-normalized as views ÷ days since publish date (current date − posted date), falling back to multi-check growth only when publish date is unavailable. Sort by Views / Day to spot fast-rising recent breakouts immediately.")
                }

                card(
                    title: "4. Traffic by Platform (3-Way Split & Match Top-N)",
                    icon: "chart.bar.xaxis",
                    tint: .cyan
                ) {
                    bullet("3-Way Split", "Separates TikTok, YouTube Shorts, and YouTube Long-Form so 30-second vertical feeds are never averaged together with 10-minute search videos.")
                    bullet("Shorts vs TikTok Scope", "Switch the chart scope to Shorts vs TikTok for a pure short-form vertical comparison.")
                    bullet("Match Top-N", "Compares an equal number of top-performing videos (up to 15) from each active series so a deeper 80-video YouTube scrape does not unfairly drag its median down against a 15-video TikTok scrape.")
                    bullet("Compare · Distribution · Trend", "Use Compare for Median / Organic vs Ads / Views/Day / Ceiling, Distribution for log-scale spread (diamond = median, larger red point = breakout outlier), and Trend for momentum over publish month or repeat scrapes.")
                }

                card(
                    title: "5. YouTube Short-Form vs. Long-Form Tabs & Creator Resolution",
                    icon: "play.rectangle.on.rectangle",
                    tint: .pink
                ) {
                    bullet("Format-Isolated Medians", "Switching between Short-Form, Long-Form, and All YouTube recalculates KPIs, Breakout Outliers, Breakout Videos, and Top 10 Creators strictly within that format—preventing Shorts medians from distorting Long-Form outlier multipliers.")
                    bullet("Resolve Creators Button", "YouTube's search-results Shorts shelf omits channel handles. New scrapes automatically resolve real @handles via YouTube oEmbed, and the Resolve N creators button backfills any older @youtube_shorts rows in one click.")
                    bullet("Format-Aware Briefs", "On YouTube, Generate Brief lets you choose Long-Form (Title/Thumbnail packaging, 0–30s intro hooks, chaptered outline, description/end-screen CTAs), Shorts (0–3s hooks, 15–30s shot list), or Combined (Long-Form pillar + Shorts cutdowns).")
                }

                card(
                    title: "6. Small-Creator Breakout Ratio (Views ÷ Followers)",
                    icon: "bolt.fill",
                    tint: .orange
                ) {
                    bullet("Why Audience Size Matters", "A 1M-view video from a 5M-subscriber channel is expected; a 400K-view video from a 5K-follower creator is a pure hook/topic signal you can replicate with a new account or UGC creator.")
                    bullet("Punching Above Weight Badge (≥5× Followers)", "Videos earning at least 5× their creator's follower/subscriber count receive an amber ⚡️ badge (e.g. 18.4× fol) on Dashboards, Top Creators, and Niche Explorer. Hover over the badge to see the exact Views ÷ Followers math.")
                    bullet("Fetch Followers Button", "Click Fetch followers (N) on any Research or Niche Dashboard to pull subscriber/follower counts for creators in the active slice and save them to SQLite, then sort by Views ÷ Followers to surface high-leverage small creators for UGC outreach.")
                }

                card(
                    title: "7. One-Click Batch Refresh & Momentum Tracking",
                    icon: "arrow.trianglehead.2.clockwise.rotate.90",
                    tint: .green
                ) {
                    bullet("Why Repeat Snapshots Matter", "A single scrape shows total views; repeat scrapes across days create multi-point observation history in SQLite so you can separate videos and competitor ads that are still accelerating this week from ones that have flatlined.")
                    bullet("How to Run It", "Click Refresh All in the main toolbar or in Niche → Compare Niches. Pick Kept Niches or All Active Terms, toggle TikTok, YouTube Shorts + Long-Form, and Tracked Creators' Followers, then click Start Batch Refresh.")
                    bullet("Momentum Delta Report", "When the batch finishes, Accelerating Videos shows the five largest gains since the run began. Each row includes the view increase and, when the starting count was positive, the percentage gain. Trend charts and Ad Velocity also update automatically.")
                }

                card(
                    title: "8. Hook & Title Pattern Breakdown (Per Format)",
                    icon: "text.magnifyingglass",
                    tint: .purple
                ) {
                    bullet("Instant Format-Specific Clustering", "Clusters the top 25 videos in the active platform/format and Recency slice into 6 concrete buckets: Mistake / Myth-Bust, Listicle / Numbered, How-To / Tutorial, POV / Relatable, Song / Challenge, and Demo / General.")
                    bullet("Median Views & Slice Multiplier", "Plots each pattern's median views as an aligned bar chart and compares it against the active slice median (e.g. 2.4× the median views of the whole slice) so you know which creative angle wins in TikTok vs. YouTube Shorts vs. YouTube Long-Form.")
                    bullet("Expandable Examples & AI Refinement", "Expand a pattern to see examples. Refine with AI uses titles, hook labels and hashtags from eligible videos in the top 20. The count shows how many displayed videos received a classification. If the request takes more than ten seconds, the chart keeps its previous results.")
                }
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(SwissColor.canvas)
        .navigationTitle("Analytics & Scoring")
    }

    private func card<Content: View>(
        title: String,
        icon: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissHairline()
            Text(title.uppercased())
                .font(SwissFont.kicker)
                .tracking(1.1)
                .foregroundStyle(SwissColor.ink)
            VStack(alignment: .leading, spacing: 7) {
                content()
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bullet(_ lead: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("—")
                .foregroundStyle(SwissColor.inkTertiary)
            Text("\(Text("\(lead): ").fontWeight(.semibold).foregroundStyle(SwissColor.ink))\(Text(body).foregroundStyle(SwissColor.inkSecondary))")
                .font(SwissFont.body)
                .textSelection(.enabled)
        }
    }
}

