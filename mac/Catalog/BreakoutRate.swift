import Foundation

/// Compare paired likes and views exactly for ranking and threshold decisions.
struct BreakoutRate: Comparable, Sendable {
    let likes: UInt128
    private let views: UInt128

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
        func numerator(_ indices: Range<Int>) -> [UInt128] {
            // Little-endian words. One factor per rate plus the weight and a spare carry word.
            var sum = Array(repeating: UInt128.zero, count: terms.count + 2)
            for index in indices {
                var product = [terms[index].1]
                for (i, term) in terms.enumerated() {
                    let factor = i == index ? term.0.likes : term.0.views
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
        let lhs = numerator(0..<left.count), rhs = numerator(left.count..<terms.count)
        if lhs == rhs { return .orderedSame }
        return lhs.lexicographicallyPrecedes(rhs) ? .orderedAscending : .orderedDescending
    }
}
