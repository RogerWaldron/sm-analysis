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

struct OutlierMetricItem: Sendable {
    let id: String
    let views: Int?
    let likes: Int?
    let comments: Int?
    let shares: Int?

    var likeRate: Double? {
        guard let views, views > 0, let likes else { return nil }
        return Double(likes) / Double(views)
    }
}

enum CohortOutlierDetector {
    /// Minimum cohort size with a known metric before flagging outliers.
    static let minimumCohortSize = 4
    /// Minimum lift above the leave-one-out peer median to count as a meaningful breakout.
    static let minimumMultiplier = 1.8

    /// Detect breakout outliers within a single-platform cohort using Tukey's upper fence
    /// (`value > Q3 + 1.5 * IQR`) plus a minimum median lift (`>= 1.8×`), evaluated
    /// independently for views, likes, like rate, shares, and comments.
    static func detect(in items: [OutlierMetricItem]) -> [String: PostOutlierSummary] {
        var signalsByID: [String: [OutlierSignal]] = [:]

        evaluate(
            metric: "Views",
            isRate: false,
            entries: items.compactMap { item in item.views.map { (item.id, Double($0)) } },
            into: &signalsByID
        )
        evaluate(
            metric: "Likes",
            isRate: false,
            entries: items.compactMap { item in item.likes.map { (item.id, Double($0)) } },
            into: &signalsByID
        )
        evaluate(
            metric: "Like rate",
            isRate: true,
            entries: items.compactMap { item in item.likeRate.map { (item.id, $0) } },
            into: &signalsByID
        )
        evaluate(
            metric: "Shares",
            isRate: false,
            entries: items.compactMap { item in item.shares.map { (item.id, Double($0)) } },
            into: &signalsByID
        )
        evaluate(
            metric: "Comments",
            isRate: false,
            entries: items.compactMap { item in item.comments.map { (item.id, Double($0)) } },
            into: &signalsByID
        )

        var summaries: [String: PostOutlierSummary] = [:]
        for (id, list) in signalsByID {
            let sorted = list.sorted { lhs, rhs in
                if lhs.multiplier != rhs.multiplier { return lhs.multiplier > rhs.multiplier }
                return lhs.metric < rhs.metric
            }
            summaries[id] = PostOutlierSummary(signals: sorted)
        }
        return summaries
    }

    private static func evaluate(
        metric: String,
        isRate: Bool,
        entries: [(String, Double)],
        into output: inout [String: [OutlierSignal]]
    ) {
        let valid = entries.filter { $0.1 > 0 }
        guard valid.count >= minimumCohortSize else { return }

        for (index, candidate) in valid.enumerated() {
            var peers: [Double] = []
            peers.reserveCapacity(valid.count - 1)
            for (peerIndex, entry) in valid.enumerated() where peerIndex != index {
                peers.append(entry.1)
            }
            peers.sort()
            let median = quantile(sorted: peers, fraction: 0.5)
            guard median > 0 else { continue }
            let q1 = quantile(sorted: peers, fraction: 0.25)
            let q3 = quantile(sorted: peers, fraction: 0.75)
            let fence = q3 + 1.5 * (q3 - q1)
            let multiplier = candidate.1 / median
            if candidate.1 > fence && multiplier >= minimumMultiplier {
                let signal = OutlierSignal(
                    metric: metric,
                    value: candidate.1,
                    peerMedian: median,
                    multiplier: multiplier,
                    peerCount: peers.count,
                    isRate: isRate
                )
                output[candidate.0, default: []].append(signal)
            }
        }
    }

    private static func quantile(sorted: [Double], fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = Double(sorted.count - 1) * fraction
        let lower = sorted[Int(floor(index))]
        let upper = sorted[Int(ceil(index))]
        return lower + (upper - lower) * (index - floor(index))
    }
}
