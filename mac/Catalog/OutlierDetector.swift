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
        return value.rounded().formatted(.number.notation(.compactName))
    }

    var formattedPeerMedian: String {
        if isRate {
            return "\((peerMedian * 100).formatted(.number.precision(.fractionLength(1))))%"
        }
        return peerMedian.rounded().formatted(.number.notation(.compactName))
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
    let views: Int128?
    let likes: Int128?
    let comments: Int128?
    let shares: Int128?

    let likeRate: Double?

    init(id: ID, video: Video) {
        self.init(id: id, counts: EngagementMetrics(views: video.views, likes: video.likes, comments: video.comments, shares: video.shares),
                  likeRate: video.likeRate)
    }

    init(id: ID, counts: EngagementMetrics, likeRate: Double?) {
        self.init(id: id, totalViews: counts.views.map(Int128.init(_:)), likes: counts.likes.map(Int128.init(_:)),
                  comments: counts.comments.map(Int128.init(_:)), shares: counts.shares.map(Int128.init(_:)), likeRate: likeRate)
    }

    init(id: ID, metrics: EngagementMetrics) {
        self.init(id: id, counts: metrics, likeRate: metrics.likeRate)
    }

    init(id: ID, views: Int?, likes: Int?, comments: Int?, shares: Int?) {
        self.init(id: id, metrics: EngagementMetrics(views: views, likes: likes, comments: comments, shares: shares))
    }

    init(id: ID, totalViews: Int128?, likes: Int128?, comments: Int128?, shares: Int128?, likeRate: Double?) {
        self.id = id
        self.views = totalViews
        self.likes = likes
        self.comments = comments
        self.shares = shares
        self.likeRate = likeRate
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
    static func detect<ID: Hashable & Sendable>(in items: [OutlierMetricItem<ID>]) -> [ID: PostOutlierSummary] {
        let counts: [(String, KeyPath<OutlierMetricItem<ID>, Int128?>)] = [
            ("Views", \.views), ("Likes", \.likes), ("Shares", \.shares), ("Comments", \.comments)
        ]
        var allSignals = counts.flatMap { name, key in
            evaluate(metric: name, isRate: false, entries: items.compactMap { item in
                item[keyPath: key].flatMap { $0 >= 0 ? (item.id, $0) : nil }
            }, breakout: countBreakout)
        }
        allSignals += evaluate(metric: "Like rate", isRate: true, entries: items.compactMap { item in
            item.likeRate.flatMap { $0.isFinite && $0 >= 0 ? (item.id, $0) : nil }
        }, breakout: rateBreakout)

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
    private static func evaluate<ID: Hashable & Sendable, Value: Comparable>(
        metric: String, isRate: Bool, entries: [(ID, Value)],
        breakout: (Value, Int, (Int) -> Value) -> (value: Double, median: Double)?
    ) -> [(id: ID, signal: OutlierSignal)] {
        guard entries.count >= minimumCohortSize else { return [] }
        let sorted = entries.sorted { $0.1 < $1.1 }
        let peerCount = sorted.count - 1
        return sorted.enumerated().compactMap { skip, candidate in
            guard let result = breakout(candidate.1, peerCount, { sorted[$0 < skip ? $0 : $0 + 1].1 }) else { return nil }
            return (candidate.0, OutlierSignal(metric: metric, value: result.value, peerMedian: result.median,
                multiplier: result.value / result.median, peerCount: peerCount, isRate: isRate))
        }
    }

    private static func rateBreakout(_ value: Double, peerCount: Int, peerAt: (Int) -> Double) -> (Double, Double)? {
        guard let median = AnalyticsCore.quantile(count: peerCount, fraction: 0.5, valueAt: peerAt), median > 0,
              value / median >= minimumMultiplier,
              let q1 = AnalyticsCore.quantile(count: peerCount, fraction: 0.25, valueAt: peerAt),
              let q3 = AnalyticsCore.quantile(count: peerCount, fraction: 0.75, valueAt: peerAt),
              value > q3 + 1.5 * (q3 - q1) else { return nil }
        return (value, median)
    }

    private static func countBreakout(_ value: Int128, peerCount: Int, peerAt: (Int) -> Int128) -> (Double, Double)? {
        let span = peerCount - 1
        // Interpolated count quartiles have at most two fractional bits.
        func fourTimesQuartile(_ quarter: Int) -> WeightedCount {
            let remainder = (span % 4) * quarter
            let lower = (span / 4) * quarter + remainder / 4
            let weight = UInt128(remainder % 4)
            let base = WeightedCount(peerAt(lower))
            guard weight > 0 else { return base * 4 }
            return base * (4 - weight) + WeightedCount(peerAt(lower + 1)) * weight
        }

        let median4 = fourTimesQuartile(2)
        let candidate = WeightedCount(value)
        // candidate >= 9/5 median, and candidate > (5 Q3 - 3 Q1) / 2.
        guard median4 > WeightedCount(0), candidate * 20 >= median4 * 9,
              candidate * 8 + fourTimesQuartile(1) * 3 > fourTimesQuartile(3) * 5 else { return nil }
        let median = (Double(peerAt(span / 2)) + Double(peerAt(peerCount / 2))) / 2
        return (Double(value), median)
    }

    // Counts fit in Int128, but quartile comparisons use up to 36 times a count.
    // Split at 64 bits so that these small exact products and sums cannot overflow.
    private struct WeightedCount: Comparable {
        let high: UInt128
        let low: UInt64

        init(_ value: Int128) {
            self.init(high: 0, low: UInt128(value))
        }

        private init(high: UInt128, low: UInt128) {
            self.high = high + (low >> 64)
            self.low = UInt64(truncatingIfNeeded: low)
        }

        static func + (lhs: Self, rhs: Self) -> Self {
            Self(high: lhs.high + rhs.high, low: UInt128(lhs.low) + UInt128(rhs.low))
        }

        static func * (lhs: Self, rhs: UInt128) -> Self {
            Self(high: lhs.high * rhs, low: UInt128(lhs.low) * rhs)
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.high, lhs.low) < (rhs.high, rhs.low)
        }
    }
}
