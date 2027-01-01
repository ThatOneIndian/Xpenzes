import Foundation

/// Pure numbers for the Stats sheet (specs/group-summary.md rules 8-20, shared/fixtures/groupStats.json).
/// Amounts are in the home currency, rounded to `scale`. A stat that says nothing is nil.
struct GroupStats: Equatable {
    /// Everyone tied for a stat, and the top one's amount.
    struct Leader: Equatable {
        let ids: [UUID]
        let amount: Decimal
    }

    struct PerDay: Equatable {
        let amount: Decimal
        let days: Int
    }

    struct Day: Equatable {
        /// Start of the day.
        let day: Date
        let amount: Decimal
    }

    struct TopExpense: Equatable {
        let expenseID: Int
        let amount: Decimal
    }

    struct Adder: Equatable {
        let ids: [UUID]
        let count: Int
    }

    struct Talked: Equatable {
        let expenseID: Int
        let count: Int
    }

    struct Timeline: Equatable {
        enum Unit: String { case day, month, year }
        let unit: Unit
        /// In order, zero bars included; `day` is the first day of the bar.
        let bars: [Day]
        /// The highest bar, the earliest on a tie.
        var highest: Day? { bars.first { bar in bars.allSatisfy { $0.amount <= bar.amount } } }
    }

    /// Counted expenses.
    var count = 0
    /// Start of the first and last counted expense's day.
    var days: ClosedRange<Date>?
    var spentMost: Leader?
    var spentLeast: Leader?
    var paidMost: Leader?
    var perPerson: Decimal?
    /// How many people `perPerson` divides by.
    var sharers = 0
    var perDay: PerDay?
    var timeline: Timeline?
    var priciestDay: Day?
    var biggest: TopExpense?
    /// By category id (rule 18).
    var categoryLeaders: [String: Leader] = [:]
    var mostAdded: Adder?
    var mostTalked: Talked?

    /// Rule 8: whole days, both included, as a start and an end that isn't.
    static func bounds(_ days: ClosedRange<Date>, calendar: Calendar = .current) -> (since: Date?, until: Date?) {
        let last = calendar.startOfDay(for: days.upperBound)
        return (calendar.startOfDay(for: days.lowerBound), calendar.date(byAdding: .day, value: 1, to: last))
    }

    /// - Parameters:
    ///   - members: current members, in the group's member order.
    ///   - summary: `SpendingSummary.compute` of the same expenses, period and conversion.
    static func compute(
        expenses: [GroupExpense],
        shares: [ExpenseShare],
        members: [UUID],
        summary: SpendingSummary,
        since: Date?,
        until: Date? = nil,
        scale: Int,
        calendar: Calendar = .current,
        toHome: (GroupExpense, Decimal) -> Decimal
    ) -> GroupStats {
        var stats = GroupStats()
        let counted = expenses.filter { SpendingSummary.isCounted($0, since: since, until: until) }
        guard !counted.isEmpty else { return stats }
        stats.count = counted.count
        let round = { (value: Decimal) in Money.round(value, scale: scale) }

        var paid: [UUID: Decimal] = [:]
        var owed: [UUID: Decimal] = [:]
        var owedByCategory: [String: [UUID: Decimal]] = [:]
        var added: [UUID: Int] = [:]
        var byDay: [Date: Decimal] = [:]
        // Rule 10: one leftover minor unit per expense.
        var tolerance: Decimal = 0
        var toleranceByCategory: [String: Decimal] = [:]
        var countedByID: [Int: GroupExpense] = [:]
        for expense in counted {
            let category = expense.category ?? "general"
            let unit = toHome(expense, Decimal(sign: .plus, exponent: -expense.currency.decimals, significand: 1))
            tolerance += unit
            toleranceByCategory[category, default: 0] += unit
            for payer in expense.paidAmounts { paid[payer.userID, default: 0] += toHome(expense, payer.amount) }
            if let adder = expense.createdBy ?? expense.paidBy { added[adder, default: 0] += 1 }
            byDay[calendar.startOfDay(for: expense.createdAt), default: 0] += toHome(expense, expense.amount)
            countedByID[expense.id] = expense
        }
        for share in shares {
            guard let expense = countedByID[share.expenseID] else { continue }
            let value = toHome(expense, share.amount)
            owed[share.userID, default: 0] += value
            owedByCategory[expense.category ?? "general", default: [:]][share.userID, default: 0] += value
        }

        // Rule 10's order: members, then the summary's former members by id.
        let byID = { (a: UUID, b: UUID) in a.uuidString.lowercased() < b.uuidString.lowercased() }
        let people = members + summary.people.filter(\.isFormer).map(\.id).sorted(by: byID)

        func leader(_ ids: [UUID], _ values: [UUID: Decimal], tolerance: Decimal, lowest: Bool = false) -> Leader? {
            let amounts = ids.map { values[$0] ?? 0 }
            guard ids.count >= 2, let top = lowest ? amounts.min() : amounts.max(), round(top) > 0 else { return nil }
            let tied = zip(ids, amounts).filter { abs($1 - top) <= tolerance || round($1) == round(top) }.map(\.0)
            return tied.count == ids.count ? nil : Leader(ids: tied, amount: round(top))
        }

        stats.spentMost = leader(people, owed, tolerance: tolerance)
        stats.paidMost = leader(people, paid, tolerance: 0)
        let sharing = members.filter { round(owed[$0] ?? 0) > 0 }
        if sharing.count >= 3 { stats.spentLeast = leader(sharing, owed, tolerance: tolerance, lowest: true) }
        for (category, values) in owedByCategory {
            stats.categoryLeaders[category] = leader(people, values, tolerance: toleranceByCategory[category] ?? 0)
        }

        let total = byDay.values.reduce(0, +)
        stats.sharers = owed.values.filter { round($0) > 0 }.count
        if stats.sharers >= 2 { stats.perPerson = round(total / Decimal(stats.sharers)) }

        if let first = byDay.keys.min(), let last = byDay.keys.max() { stats.days = first...last }
        if let days = stats.days, case let (first, last) = (days.lowerBound, days.upperBound), first < last {
            let days = (calendar.dateComponents([.day], from: first, to: last).day ?? 0) + 1
            stats.perDay = PerDay(amount: round(total / Decimal(days)), days: days)
            stats.timeline = timeline(byDay, first: first, last: last, days: days, scale: scale, calendar: calendar)
            stats.priciestDay = byDay.map { Day(day: $0.key, amount: round($0.value)) }
                .min { ($1.amount, $0.day) < ($0.amount, $1.day) }
        }

        let earliest = counted.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        if counted.count >= 2 {
            var best: TopExpense?
            for expense in earliest {
                let amount = round(toHome(expense, expense.amount))
                if best.map({ amount > $0.amount }) ?? true { best = TopExpense(expenseID: expense.id, amount: amount) }
            }
            stats.biggest = best
        }
        if let most = counted.map(\.commentCount).max(), most > 0,
           let expense = earliest.first(where: { $0.commentCount == most }) {
            stats.mostTalked = Talked(expenseID: expense.id, count: most)
        }

        let adders = people + added.keys.filter { !people.contains($0) }.sorted(by: byID)
        if adders.count >= 2, let most = added.values.max() {
            let ids = adders.filter { added[$0] == most }
            if ids.count < adders.count { stats.mostAdded = Adder(ids: ids, count: most) }
        }
        return stats
    }

    /// Rule 15.
    private static func timeline(_ byDay: [Date: Decimal], first: Date, last: Date, days: Int, scale: Int,
                                 calendar: Calendar) -> Timeline {
        let start = calendar.dateComponents([.year, .month], from: first)
        let end = calendar.dateComponents([.year, .month], from: last)
        let years = (end.year ?? 0) - (start.year ?? 0)
        let months = years * 12 + (end.month ?? 0) - (start.month ?? 0) + 1
        let (unit, component, count): (Timeline.Unit, Calendar.Component, Int) =
            days <= 31 ? (.day, .day, days) : months <= 24 ? (.month, .month, months) : (.year, .year, years + 1)
        let barStart = { (day: Date) in calendar.dateInterval(of: component, for: day)?.start ?? day }
        var sums: [Date: Decimal] = [:]
        for (day, amount) in byDay { sums[barStart(day), default: 0] += amount }
        let origin = barStart(first)
        let bars = (0..<count).compactMap { calendar.date(byAdding: component, value: $0, to: origin) }.map(barStart)
        return Timeline(unit: unit, bars: bars.map { Day(day: $0, amount: Money.round(sums[$0] ?? 0, scale: scale)) })
    }
}
