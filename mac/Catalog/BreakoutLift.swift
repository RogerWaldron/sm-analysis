import Foundation

/// Candidate divided by the mean of the two middle peers. Odd cohorts repeat the middle peer.
struct BreakoutLift: Comparable, Sendable {
    private struct Fraction: Sendable {
        let n: UInt128
        let d: UInt128

        init(_ count: Int128) { n = UInt128(count); d = 1 }
        init(_ rate: BreakoutRate) { n = rate.likes; d = rate.views }
        var value: Double { Double(n) / Double(d) }
    }

    private let candidate: Fraction
    private let lower: Fraction
    private let upper: Fraction

    init?(count: Int128, lower: Int128, upper: Int128) {
        guard count >= 0, lower >= 0, upper >= lower, upper > 0 else { return nil }
        candidate = Fraction(count)
        self.lower = Fraction(lower)
        self.upper = Fraction(upper)
    }

    init?(rate: BreakoutRate, lower: BreakoutRate, upper: BreakoutRate) {
        guard upper >= lower, upper.likes > 0 else { return nil }
        candidate = Fraction(rate)
        self.lower = Fraction(lower)
        self.upper = Fraction(upper)
    }

    var value: Double { candidate.value }
    var peerMedian: Double { (lower.value + upper.value) / 2 }
    var multiplier: Double { value / peerMedian }

    private var hasUnitDenominators: Bool { candidate.d == 1 && lower.d == 1 && upper.d == 1 }

    // Compare A.candidate × (B.lower + B.upper) with the reverse product.
    // The factor of two cancels. Clear the six denominators for mixed or rate evidence.
    private func products(against other: Self) -> [[UInt128]] {
        let common = [candidate.n, other.candidate.d, lower.d, upper.d]
        return [common + [other.lower.n, other.upper.d], common + [other.upper.n, other.lower.d]]
    }

    private func compare(_ other: Self) -> ComparisonResult {
        if hasUnitDenominators && other.hasUnitDenominators {
            // Each endpoint is at most Int128.max, so the sum fits UInt128.
            let lhs = candidate.n.multipliedFullWidth(by: other.lower.n + other.upper.n)
            let rhs = other.candidate.n.multipliedFullWidth(by: lower.n + upper.n)
            if lhs == rhs { return .orderedSame }
            return lhs < rhs ? .orderedAscending : .orderedDescending
        }
        return ExactProducts.compare(products(against: other), other.products(against: self))
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.compare(rhs) == .orderedAscending }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.compare(rhs) == .orderedSame }

    /// Compare wide products once per ranking decision. Each list owns its tie rule.
    static func descending(_ lhs: Self?, _ rhs: Self?, tie: @autoclosure () -> Bool) -> Bool {
        switch (lhs, rhs) {
        case let (left?, right?):
            switch left.compare(right) {
            case .orderedDescending: true
            case .orderedAscending: false
            case .orderedSame: tie()
            }
        case (.some, .none): true
        case (.none, .some): false
        case (.none, .none): tie()
        }
    }
}
