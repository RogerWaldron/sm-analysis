/// A median of nonnegative whole counts is always a whole or half view.
struct ViewMedian: Comparable, Sendable {
    private let twice: Int128

    init?(_ counts: [Int]) {
        self.init(ordered: counts.filter { $0 >= 0 }.sorted())
    }

    /// Measured counts in either ascending or descending order.
    init?(ordered counts: [Int]) {
        guard !counts.isEmpty else { return nil }
        let a = counts[(counts.count - 1) / 2], b = counts[counts.count / 2]
        guard a >= 0, b >= 0 else { return nil }
        twice = Int128(a) + Int128(b)
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.twice < rhs.twice }

    var value: Double { Double(twice) / 2 }
    var decimalText: String { String(twice / 2) + (twice.isMultiple(of: 2) ? "" : ".5") }

    func multiple(of baseline: Self) -> Double? {
        baseline.twice > 0 ? value / baseline.value : nil
    }

    func reaches(_ numerator: UInt, over denominator: UInt, of baseline: Self) -> Bool {
        guard denominator > 0, baseline.twice > 0 else { return false }
        return UInt128(twice) * UInt128(denominator) >= UInt128(baseline.twice) * UInt128(numerator)
    }
}
