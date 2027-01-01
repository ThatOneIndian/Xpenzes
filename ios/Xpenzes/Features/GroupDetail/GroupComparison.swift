import Foundation

/// Two groups side by side, all time, in the home currency (specs/group-summary.md rules 27-30).
struct GroupComparison: Equatable {
    struct Side: Equatable {
        let total: Decimal
        let count: Int
        let perPerson: Decimal?
        let perDay: Decimal?
        let biggest: Decimal?
        let categories: [String: Decimal]
    }

    struct Category: Equatable, Identifiable {
        let id: String
        let left: Decimal
        let right: Decimal
        /// Whole percent of the biggest amount in any row.
        let leftBar: Int
        let rightBar: Int
    }

    let left: Side
    let right: Side
    let categories: [Category]

    init(left: Side, right: Side) {
        self.left = left
        self.right = right
        let top = max(left.categories.values.max() ?? 0, right.categories.values.max() ?? 0)
        let bar = { (amount: Decimal) -> Int in
            guard top > 0 else { return 0 }
            var percent = amount * 100 / top, rounded = Decimal()
            NSDecimalRound(&rounded, &percent, 0, .plain)
            return NSDecimalNumber(decimal: rounded).intValue
        }
        categories = Set(left.categories.keys).union(right.categories.keys).map { id in
            let l = left.categories[id] ?? 0, r = right.categories[id] ?? 0
            return Category(id: id, left: l, right: r, leftBar: bar(l), rightBar: bar(r))
        }
        .sorted { ($1.left + $1.right, $0.id) < ($0.left + $0.right, $1.id) }
    }

    static func side(_ data: GroupDetailData, scale: Int, calendar: Calendar = .current,
                     toHome: (GroupExpense, Decimal) -> Decimal) -> Side {
        let members = data.members.map(\.userID)
        let summary = SpendingSummary.compute(expenses: data.expenses, shares: data.shares, members: members,
                                              since: nil, scale: scale, toHome: toHome)
        let stats = GroupStats.compute(expenses: data.expenses, shares: data.shares, members: members, summary: summary,
                                       since: nil, scale: scale, calendar: calendar, toHome: toHome)
        return Side(total: summary.total, count: summary.count, perPerson: stats.perPerson, perDay: stats.perDay?.amount,
                    biggest: stats.biggest?.amount,
                    categories: Dictionary(uniqueKeysWithValues: summary.categories.map { ($0.id, $0.amount) }))
    }
}
