import Foundation

struct OutlierSignal: Identifiable, Sendable {
    let metric: String
    let value: Double
    let peerMedian: Double
    let multiplier: Double
    let peerCount: Int
    let isRate: Bool

    var id: String { metric }

    var badgeText: String {
        "\(multiplier.formatted(.number.precision(.fractionLength(1))))× \(metric.lowercased())"
    }

    var formattedValue: String {
        if isRate {
            return "\((value * 100).formatted(.number.precision(.fractionLength(1))))%"
        }
        return Int(value.rounded()).formatted(.number.notation(.compactName))
    }

    var formattedPeerMedian: String {
        if isRate {
            return "\((peerMedian * 100).formatted(.number.precision(.fractionLength(1))))%"
        }
        return Int(peerMedian.rounded()).formatted(.number.notation(.compactName))
    }

    var detailText: String {
        "\(formattedValue) \(metric.lowercased()) vs. \(formattedPeerMedian) peer median (\(multiplier.formatted(.number.precision(.fractionLength(1))))× across \(peerCount) peers)"
    }
}

struct PostOutlierSummary: Sendable {
    let signals: [OutlierSignal]

    var best: OutlierSignal? { signals.first }
    var maxMultiplier: Double { signals.first?.multiplier ?? 0 }
}

struct OutlierMetricItem<ID: Hashable & Sendable>: Sendable {
    let id: ID
    let metrics: EngagementMetrics

    init(id: ID, metrics: EngagementMetrics) {
        self.id = id
        self.metrics = metrics
    }

    init(id: ID, views: Int?, likes: Int?, comments: Int?, shares: Int?) {
        self.id = id
        self.metrics = EngagementMetrics(views: views, likes: likes, comments: comments, shares: shares)
    }

    var views: Int? { metrics.views }
    var likes: Int? { metrics.likes }
    var comments: Int? { metrics.comments }
    var shares: Int? { metrics.shares }
    var likeRate: Double? { metrics.likeRate }
}

enum CohortOutlierDetector {
    /// Minimum cohort size with a known metric before flagging outliers.
    static let minimumCohortSize = 4
    /// Minimum lift above the leave-one-out peer median to count as a meaningful breakout.
    static let minimumMultiplier = 1.8

    /// Detect breakout outliers within a single-platform cohort using Tukey's upper fence
    /// (`value > Q3 + 1.5 * IQR`) plus a minimum median lift (`>= 1.8×`), evaluated
    /// independently for views, likes, like rate, shares, and comments.
    static func detect<ID: Hashable & Sendable>(in items: [OutlierMetricItem<ID>]) -> [ID: PostOutlierSummary] {
        let metricPasses: [(metric: String, isRate: Bool, entries: [(ID, Double)])] = [
            ("Views", false, items.compactMap { item in item.views.map { (item.id, Double($0)) } }),
            ("Likes", false, items.compactMap { item in item.likes.map { (item.id, Double($0)) } }),
            ("Like rate", true, items.compactMap { item in item.likeRate.map { (item.id, $0) } }),
            ("Shares", false, items.compactMap { item in item.shares.map { (item.id, Double($0)) } }),
            ("Comments", false, items.compactMap { item in item.comments.map { (item.id, Double($0)) } }),
        ]

        let allSignals: [(id: ID, signal: OutlierSignal)] = metricPasses.flatMap { pass in
            evaluate(metric: pass.metric, isRate: pass.isRate, entries: pass.entries)
        }

        let grouped = Dictionary(grouping: allSignals, by: \.id)
        return grouped.mapValues { pairs in
            let sorted = pairs.map(\.signal).sorted { lhs, rhs in
                if lhs.multiplier != rhs.multiplier { return lhs.multiplier > rhs.multiplier }
                return lhs.metric < rhs.metric
            }
            return PostOutlierSummary(signals: sorted)
        }
    }

    /// O(N log N) leave-one-out Tukey upper-fence evaluation: sorts once up front and
    /// computes leave-one-out quantiles in O(1) via index skipping.
    private static func evaluate<ID: Hashable & Sendable>(
        metric: String,
        isRate: Bool,
        entries: [(ID, Double)]
    ) -> [(id: ID, signal: OutlierSignal)] {
        let sortedValid = entries.filter { $0.1 > 0 }.sorted { $0.1 < $1.1 }
        guard sortedValid.count >= minimumCohortSize else { return [] }
        let peerCount = sortedValid.count - 1

        return sortedValid.enumerated().compactMap { skipIndex, candidate in
            let peerAt: (Int) -> Double = { k in
                sortedValid[k < skipIndex ? k : k + 1].1
            }
            guard let median = AnalyticsCore.quantile(count: peerCount, fraction: 0.5, valueAt: peerAt),
                  median > 0,
                  let q1 = AnalyticsCore.quantile(count: peerCount, fraction: 0.25, valueAt: peerAt),
                  let q3 = AnalyticsCore.quantile(count: peerCount, fraction: 0.75, valueAt: peerAt) else {
                return nil
            }
            let fence = q3 + 1.5 * (q3 - q1)
            let multiplier = candidate.1 / median
            guard candidate.1 > fence && multiplier >= minimumMultiplier else { return nil }
            return (
                id: candidate.0,
                signal: OutlierSignal(
                    metric: metric,
                    value: candidate.1,
                    peerMedian: median,
                    multiplier: multiplier,
                    peerCount: peerCount,
                    isRate: isRate
                )
            )
        }
    }
}
