import SwiftUI

enum BatchRefreshScope: String, CaseIterable, Identifiable {
    case keptNiches = "Kept Niches"
    case allActive = "All Active Terms"

    var id: String { rawValue }
}

struct BatchRefreshLogItem: Identifiable {
    let id = UUID()
    let label: String
    let detail: String
    let succeeded: Bool
}

struct MomentumDeltaItem: Identifiable {
    let id: String
    let platformLabel: String
    let handle: String
    let title: String
    let previousViews: Int
    let latestViews: Int

    var deltaViews: Int { latestViews - previousViews }
    var deltaPercent: Double {
        guard previousViews > 0 else { return 0 }
        return Double(deltaViews) / Double(previousViews)
    }
}

enum BatchRefreshStore {
    private static let lastRefreshKey = "SMAnalysis.lastBatchRefreshAt"

    static var lastRefreshDate: Date? {
        let ts = UserDefaults.standard.double(forKey: lastRefreshKey)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    static func recordRefreshNow() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastRefreshKey)
    }
}

struct BatchRefreshSheet: View {
    let keptNiches: [String]
    let allActiveTerms: [String]
    let trackedCreators: [Creator]
    let librarySnapshot: Library
    let onImportPosts: ([NichePost], String, String, String, String?) async throws -> Int
    let onFetchFollowers: (String, [String]) async throws -> Int
    let latestLibrary: () -> Library

    @Environment(\.dismiss) private var dismiss
    @State private var scope: BatchRefreshScope = .keptNiches
    @State private var includeTikTok = true
    @State private var includeYouTube = true
    @State private var includeTrackedCreators = true
    @State private var running = false
    @State private var cancelled = false
    @State private var completedSteps = 0
    @State private var totalSteps = 0
    @State private var currentStepLabel = ""
    @State private var logs: [BatchRefreshLogItem] = []
    @State private var deltas: [MomentumDeltaItem] = []
    @State private var finishedSummary: String?
    @State private var lastRefresh: Date? = BatchRefreshStore.lastRefreshDate

    private var targetTerms: [String] {
        switch scope {
        case .keptNiches: return keptNiches
        case .allActive: return allActiveTerms
        }
    }

    private var plannedStepsCount: Int {
        let perTopic = (includeTikTok ? 1 : 0) + (includeYouTube ? 1 : 0)
        var count = targetTerms.count * perTopic
        if includeTrackedCreators && !trackedCreators.isEmpty {
            let hasTT = trackedCreators.contains { $0.accounts.contains { $0.platform == "tiktok" } }
            let hasYT = trackedCreators.contains { $0.accounts.contains { $0.platform == "youtube" } }
            if hasTT { count += 1 }
            if hasYT { count += 1 }
        }
        return count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Batch Refresh for Momentum Tracking")
                        .font(.title2.bold())
                    Text("Records fresh video snapshots across your saved niches and tracked creators so Trend charts, Ad Velocity (views/day), and breakout deltas stay up to date.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let lastRefresh {
                        Text("Last batch refresh: \(lastRefresh.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .disabled(running)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("Scope").font(.callout.weight(.medium))
                    Picker("Scope", selection: $scope) {
                        Text("Kept Niches (\(keptNiches.count))").tag(BatchRefreshScope.keptNiches)
                        Text("All Active Terms (\(allActiveTerms.count))").tag(BatchRefreshScope.allActive)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(running)
                    Spacer()
                }

                HStack(spacing: 16) {
                    Toggle("TikTok videos", isOn: $includeTikTok).disabled(running)
                    Toggle("YouTube Shorts + Long-Form", isOn: $includeYouTube).disabled(running)
                    Toggle("Tracked creators' followers (\(trackedCreators.count))", isOn: $includeTrackedCreators)
                        .disabled(running || trackedCreators.isEmpty)
                }
                .font(.callout)
            }
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))

            if running || totalSteps > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        if running {
                            ProgressView().controlSize(.small)
                            Text(currentStepLabel).font(.caption).lineLimit(1)
                        } else if let finishedSummary {
                            Image(systemName: cancelled ? "stop.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(cancelled ? .orange : .green)
                            Text(finishedSummary).font(.caption.weight(.medium))
                        }
                        Spacer()
                        Text("\(completedSteps)/\(max(1, totalSteps))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(completedSteps), total: Double(max(1, totalSteps)))
                }
            }

            if !deltas.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Accelerating Videos Since Last Snapshot", systemImage: "chart.line.uptrend.xyaxis")
                        .font(.headline)
                        .foregroundStyle(.green)
                    ForEach(deltas.prefix(5)) { item in
                        HStack(spacing: 8) {
                            Text("@\(item.handle)").font(.caption.weight(.semibold))
                            Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Text("+\(item.deltaViews.formatted(.number.notation(.compactName))) (+\((item.deltaPercent * 100).formatted(.number.precision(.fractionLength(1))))%)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }
                .padding(10)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if !logs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(logs) { item in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: item.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(item.succeeded ? .green : .orange)
                                    .font(.caption)
                                Text(item.label).font(.caption.weight(.semibold))
                                Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 190)
                .padding(10)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            }

            Spacer(minLength: 0)

            HStack {
                Text(plannedStepsCount == 0
                    ? "Select at least one niche/platform to refresh."
                    : "\(plannedStepsCount) refresh step(s) queued using Firecrawl Local (\(FirecrawlKeyStore.loadLocalURL())).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if running {
                    Button("Stop", role: .destructive) {
                        cancelled = true
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("Start Batch Refresh", systemImage: "arrow.clockwise") {
                        runBatchRefresh()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(plannedStepsCount == 0)
                }
            }
        }
        .padding(20)
        .frame(width: 640, height: 500)
        .onAppear {
            if keptNiches.isEmpty && !allActiveTerms.isEmpty {
                scope = .allActive
            }
        }
    }

    private func runBatchRefresh() {
        let terms = targetTerms
        let localURL = FirecrawlKeyStore.loadLocalURL()
        let beforeViews: [String: Int] = Dictionary(
            uniqueKeysWithValues: librarySnapshot.videos.compactMap { v in
                v.views.map { (v.id, $0) }
            }
        )

        running = true
        cancelled = false
        logs = []
        deltas = []
        finishedSummary = nil
        completedSteps = 0
        totalSteps = plannedStepsCount

        Task {
            var totalVideosSaved = 0
            var totalCreatorsUpdated = 0
            var failedCount = 0

            for term in terms {
                if cancelled { break }
                if includeTikTok {
                    currentStepLabel = "Scraping TikTok for \"\(term)\"…"
                    do {
                        let posts = try await FirecrawlLocalScraper.scrapeTopicVideos(
                            topic: term,
                            localBaseURL: localURL
                        )
                        let saved = try await onImportPosts(
                            posts,
                            term,
                            "Batch refresh (TikTok)",
                            "anonymous",
                            nil
                        )
                        totalVideosSaved += saved
                        let withViews = posts.filter { $0.views != nil }.count
                        logs.append(BatchRefreshLogItem(
                            label: "TikTok · \(term)",
                            detail: "Saved \(saved) video(s) (\(withViews) with views)",
                            succeeded: true
                        ))
                    } catch {
                        failedCount += 1
                        logs.append(BatchRefreshLogItem(
                            label: "TikTok · \(term)",
                            detail: error.localizedDescription,
                            succeeded: false
                        ))
                    }
                    completedSteps += 1
                }

                if cancelled { break }
                if includeYouTube {
                    currentStepLabel = "Scraping YouTube Shorts & Long-Form for \"\(term)\"…"
                    do {
                        let posts = try await YouTubeLocalScraper.scrapeTopicVideos(
                            topic: term,
                            localBaseURL: localURL
                        )
                        let saved = try await onImportPosts(
                            posts,
                            term,
                            "Batch refresh (YouTube)",
                            "anonymous",
                            nil
                        )
                        totalVideosSaved += saved
                        let withViews = posts.filter { $0.views != nil }.count
                        logs.append(BatchRefreshLogItem(
                            label: "YouTube · \(term)",
                            detail: "Saved \(saved) video(s) (\(withViews) with views)",
                            succeeded: true
                        ))
                    } catch {
                        failedCount += 1
                        logs.append(BatchRefreshLogItem(
                            label: "YouTube · \(term)",
                            detail: error.localizedDescription,
                            succeeded: false
                        ))
                    }
                    completedSteps += 1
                }
            }

            if !cancelled && includeTrackedCreators && !trackedCreators.isEmpty {
                let ttHandles = trackedCreators.flatMap { $0.accounts.filter { $0.platform == "tiktok" }.map(\.handle) }
                if !ttHandles.isEmpty {
                    currentStepLabel = "Refreshing follower counts for \(ttHandles.count) tracked TikTok creator(s)…"
                    do {
                        let updated = try await onFetchFollowers("tiktok", ttHandles)
                        totalCreatorsUpdated += updated
                        logs.append(BatchRefreshLogItem(
                            label: "Tracked TikTok creators",
                            detail: "Updated follower counts for \(updated) creator(s)",
                            succeeded: true
                        ))
                    } catch {
                        failedCount += 1
                        logs.append(BatchRefreshLogItem(
                            label: "Tracked TikTok creators",
                            detail: error.localizedDescription,
                            succeeded: false
                        ))
                    }
                    completedSteps += 1
                }

                if !cancelled {
                    let ytHandles = trackedCreators.flatMap { $0.accounts.filter { $0.platform == "youtube" }.map(\.handle) }
                    if !ytHandles.isEmpty {
                        currentStepLabel = "Refreshing subscriber counts for \(ytHandles.count) tracked YouTube creator(s)…"
                        do {
                            let updated = try await onFetchFollowers("youtube", ytHandles)
                            totalCreatorsUpdated += updated
                            logs.append(BatchRefreshLogItem(
                                label: "Tracked YouTube creators",
                                detail: "Updated subscriber counts for \(updated) creator(s)",
                                succeeded: true
                            ))
                        } catch {
                            failedCount += 1
                            logs.append(BatchRefreshLogItem(
                                label: "Tracked YouTube creators",
                                detail: error.localizedDescription,
                                succeeded: false
                            ))
                        }
                        completedSteps += 1
                    }
                }
            }

            let afterLibrary = latestLibrary()
            deltas = afterLibrary.videos.compactMap { v -> MomentumDeltaItem? in
                guard let prev = beforeViews[v.id], let now = v.views, now > prev else { return nil }
                return MomentumDeltaItem(
                    id: v.id,
                    platformLabel: v.platformLabel,
                    handle: v.handle,
                    title: v.name,
                    previousViews: prev,
                    latestViews: now
                )
            }.sorted { $0.deltaViews > $1.deltaViews }

            BatchRefreshStore.recordRefreshNow()
            lastRefresh = BatchRefreshStore.lastRefreshDate

            let statusPrefix = cancelled ? "Stopped early" : "Refresh complete"
            let creatorNote = totalCreatorsUpdated > 0 ? ", \(totalCreatorsUpdated) creator(s) updated" : ""
            let failNote = failedCount > 0 ? " (\(failedCount) warning\(failedCount == 1 ? "" : "s"))" : ""
            finishedSummary = "\(statusPrefix): \(totalVideosSaved) video snapshot(s) saved\(creatorNote)\(failNote)."
            running = false
        }
    }
}
