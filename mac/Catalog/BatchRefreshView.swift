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

enum AutoRefreshSchedule: Int, CaseIterable, Identifiable {
    case off = 0
    case daily = 1
    case everyThreeDays = 3
    case weekly = 7

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .off: "Off"
        case .daily: "Daily"
        case .everyThreeDays: "Every 3d"
        case .weekly: "Weekly"
        }
    }
}

enum BatchRefreshStore {
    private static let lastRefreshKey = "SMAnalysis.lastBatchRefreshAt"
    private static let scheduleDaysKey = "SMAnalysis.autoRefreshDays"

    static var lastRefreshDate: Date? {
        let ts = UserDefaults.standard.double(forKey: lastRefreshKey)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    static func recordRefreshNow() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastRefreshKey)
    }

    static var schedule: AutoRefreshSchedule {
        get {
            let days = UserDefaults.standard.integer(forKey: scheduleDaysKey)
            return AutoRefreshSchedule(rawValue: days) ?? .off
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: scheduleDaysKey)
        }
    }

    static var isDueForBackgroundRefresh: Bool {
        let interval = schedule.rawValue
        guard interval > 0 else { return false }
        guard let last = lastRefreshDate else { return true }
        return Date().timeIntervalSince(last) >= Double(interval) * 86_400.0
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
    @State private var autoSchedule: AutoRefreshSchedule = BatchRefreshStore.schedule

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
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("MOMENTUM TRACKING")
                    Text("Batch Refresh")
                        .font(.system(size: 22, weight: .bold))
                        .tracking(-0.4)
                        .foregroundStyle(SwissColor.ink)
                    if let lastRefresh {
                        Text("Last refresh: \(lastRefresh.formatted(date: .abbreviated, time: .shortened))")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .disabled(running)
            }

            SwissHairline(strong: true)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    SwissKicker("Scope")
                    Button("Kept Niches (\(keptNiches.count))") { scope = .keptNiches }
                        .buttonStyle(SwissOutlineButtonStyle(active: scope == .keptNiches, compact: true))
                        .disabled(running)
                    Button("All Active (\(allActiveTerms.count))") { scope = .allActive }
                        .buttonStyle(SwissOutlineButtonStyle(active: scope == .allActive, compact: true))
                        .disabled(running)
                    Spacer()
                }

                HStack(spacing: 18) {
                    Toggle("TikTok videos", isOn: $includeTikTok).disabled(running)
                    Toggle("YouTube Shorts + Long-Form", isOn: $includeYouTube).disabled(running)
                    Toggle("Tracked creators (\(trackedCreators.count))", isOn: $includeTrackedCreators)
                        .disabled(running || trackedCreators.isEmpty)
                }
                .font(SwissFont.body)

                HStack(spacing: 8) {
                    SwissKicker("Auto-Refresh")
                    ForEach(AutoRefreshSchedule.allCases) { option in
                        Button(option.label) {
                            autoSchedule = option
                            BatchRefreshStore.schedule = option
                        }
                        .buttonStyle(SwissOutlineButtonStyle(active: autoSchedule == option, compact: true))
                        .disabled(running)
                    }
                    Spacer()
                }
            }

            if running || totalSteps > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    SwissHairline()
                    HStack {
                        if running {
                            ProgressView().controlSize(.mini)
                            Text(currentStepLabel).font(SwissFont.micro).foregroundStyle(SwissColor.ink).lineLimit(1)
                        } else if let finishedSummary {
                            Rectangle()
                                .fill(cancelled ? SwissColor.caution : SwissColor.positive)
                                .frame(width: 6, height: 6)
                            Text(finishedSummary).font(SwissFont.microStrong).foregroundStyle(SwissColor.ink)
                        }
                        Spacer()
                        Text("\(completedSteps)/\(max(1, totalSteps))")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                    .padding(.top, 4)
                    ProgressView(value: Double(completedSteps), total: Double(max(1, totalSteps)))
                        .tint(SwissColor.ink)
                }
            }

            if !deltas.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SwissHairline()
                    SwissKicker("Accelerating Videos", color: SwissColor.positive)
                        .padding(.top, 4)
                    ForEach(deltas.prefix(5)) { item in
                        HStack(spacing: 10) {
                            Text("@\(item.handle)")
                                .font(SwissFont.microStrong)
                                .foregroundStyle(SwissColor.ink)
                                .frame(width: 110, alignment: .leading)
                                .lineLimit(1)
                            Text(item.title)
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                                .lineLimit(1)
                            Spacer()
                            Text("+\(SwissNumber.compact(item.deltaViews)) (+\((item.deltaPercent * 100).formatted(.number.precision(.fractionLength(1))))%)")
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.positive)
                        }
                    }
                }
            }

            if !logs.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    SwissHairline()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(logs) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    Rectangle()
                                        .fill(item.succeeded ? SwissColor.positive : SwissColor.accent)
                                        .frame(width: 5, height: 5)
                                        .padding(.top, 5)
                                    Text(item.label)
                                        .font(SwissFont.microStrong)
                                        .foregroundStyle(SwissColor.ink)
                                    Text(item.detail)
                                        .font(SwissFont.micro)
                                        .foregroundStyle(SwissColor.inkSecondary)
                                    Spacer()
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                    }
                    .frame(maxHeight: 190)
                }
            }

            Spacer(minLength: 0)

            SwissHairline()

            HStack {
                Text(plannedStepsCount == 0
                    ? "Select at least one niche or platform."
                    : "\(plannedStepsCount) step(s) queued · \(FirecrawlKeyStore.loadLocalURL())")
                    .font(SwissFont.microTabular)
                    .foregroundStyle(SwissColor.inkSecondary)
                Spacer()
                if running {
                    Button("Stop") { cancelled = true }
                        .buttonStyle(SwissOutlineButtonStyle(destructive: true))
                } else {
                    Button("Start Refresh") { runBatchRefresh() }
                        .buttonStyle(SwissPrimaryButtonStyle())
                        .disabled(plannedStepsCount == 0)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 520, idealWidth: 640, minHeight: 400, idealHeight: 500)
        .background(SwissColor.surface)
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
