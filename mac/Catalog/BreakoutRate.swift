import Foundation

/// Compare paired likes and views exactly for ranking and threshold decisions.
struct BreakoutRate: Comparable, Sendable {
    let likes: UInt128
    let views: UInt128

    static let organicHitThreshold = Self(perThousand: 30)
    static let lowEngagementThreshold = Self(perThousand: 5)

    private init(perThousand: UInt8) {
        likes = UInt128(perThousand)
        views = 1000
    }

    init?(likes: Int128, views: Int128) {
        guard likes >= 0, views > 0 else { return nil }
        self.likes = UInt128(likes)
        self.views = UInt128(views)
    }

    init?(_ observation: EngagementMetrics) {
        guard let likes = observation.likes, let views = observation.views else { return nil }
        self.init(likes: Int128(likes), views: Int128(views))
    }

    var value: Double { Double(likes) / Double(views) }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.likes.multipliedFullWidth(by: rhs.views) < rhs.likes.multipliedFullWidth(by: lhs.views)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.likes.multipliedFullWidth(by: rhs.views) == rhs.likes.multipliedFullWidth(by: lhs.views)
    }

    /// Compare weighted sums over a common denominator. At most five rates contribute
    /// (candidate and two endpoints per quartile), independent of cohort size.
    static func compare(_ left: [(Self, UInt128)], _ right: [(Self, UInt128)]) -> ComparisonResult {
        let terms = left + right
        let products = terms.indices.map { index in
            [terms[index].1] + terms.indices.map { i in i == index ? terms[i].0.likes : terms[i].0.views }
        }
        return ExactProducts.compare(Array(products.prefix(left.count)), Array(products.dropFirst(left.count)))
    }
}

/// Compare two sums of unsigned products without rounding. The rate fence and lift
/// each have at most six factors per product, independent of cohort size.
enum ExactProducts {
    static func compare(_ left: [[UInt128]], _ right: [[UInt128]]) -> ComparisonResult {
        // Little-endian words. Each factor needs at most one word, plus one for summation.
        let width = max(left.map(\.count).max() ?? 0, right.map(\.count).max() ?? 0) + 1
        func sum(_ terms: [[UInt128]]) -> [UInt128] {
            var sum = Array(repeating: UInt128.zero, count: width)
            for factors in terms {
                var product: [UInt128] = [1]
                for factor in factors {
                    var carry: UInt128 = 0
                    for j in product.indices {
                        let (high, low) = product[j].multipliedFullWidth(by: factor)
                        let (word, overflow) = low.addingReportingOverflow(carry)
                        product[j] = word
                        carry = high + (overflow ? 1 : 0)
                    }
                    if carry != 0 { product.append(carry) }
                }
                var carry = false
                for j in sum.indices {
                    let (partial, first) = sum[j].addingReportingOverflow(j < product.count ? product[j] : 0)
                    let (word, second) = partial.addingReportingOverflow(carry ? 1 : 0)
                    sum[j] = word
                    carry = first || second
                }
            }
            return sum.reversed()
        }
        let lhs = sum(left), rhs = sum(right)
        if lhs == rhs { return .orderedSame }
        return lhs.lexicographicallyPrecedes(rhs) ? .orderedAscending : .orderedDescending
    }
}
