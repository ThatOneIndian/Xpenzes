import Foundation

/// What the shared picture says (specs/group-summary.md rules 21-24). Text only, so it can be tested.
struct StatsRecap: Equatable {
    enum Kind: String { case spentMost, paidMost, biggest, priciestDay, mostAdded }

    struct Row: Equatable, Identifiable {
        let kind: Kind
        let value: String
        /// The amount or count; nil when amounts are hidden.
        let detail: String?
        var id: Kind { kind }
    }

    struct Category: Equatable, Identifiable {
        let id: String
        let percent: Int
        let amount: String?
    }

    let title: String
    let dates: String
    /// nil when amounts are hidden: the number of expenses takes its place.
    let total: String?
    let count: String
    let perPerson: String?
    let rows: [Row]
    let categories: [Category]

    static func make(data: GroupDetailData, summary: SpendingSummary, stats: GroupStats, currency: Currency,
                     showNames: Bool, showAmounts: Bool) -> StatsRecap {
        let money = { (amount: Decimal) in showAmounts ? Money.format(amount, currency) : nil }
        let expenses = { (count: Int) in
            count == 1 ? String(localized: "1 expense", bundle: .ui) : String(localized: "\(count) expenses", bundle: .ui)
        }
        // Rule 22: first names for everyone, me included.
        let name = { (id: UUID) in
            data.members.first { $0.userID == id }?.firstName ?? String(localized: "Former member", bundle: .ui)
        }

        var rows: [Row] = []
        if showNames, let most = stats.spentMost {
            rows.append(Row(kind: .spentMost, value: StatsText.names(most.ids, name), detail: money(most.amount)))
        }
        if showNames, let most = stats.paidMost {
            rows.append(Row(kind: .paidMost, value: StatsText.names(most.ids, name), detail: money(most.amount)))
        }
        if let biggest = stats.biggest, let expense = data.expenses.first(where: { $0.id == biggest.expenseID }) {
            rows.append(Row(kind: .biggest, value: expense.description, detail: money(biggest.amount)))
        }
        if let day = stats.priciestDay {
            rows.append(Row(kind: .priciestDay, value: StatsText.date(day.day), detail: money(day.amount)))
        }
        if showNames, let added = stats.mostAdded {
            rows.append(Row(kind: .mostAdded, value: StatsText.names(added.ids, name), detail: expenses(added.count)))
        }

        let title: String = if !data.info.isDirect {
            data.info.name
        } else if showNames {
            data.members.map(\.firstName).joined(separator: " & ")
        } else {
            String(localized: "Stats", bundle: .ui)
        }
        let dates = stats.days.map { days in
            let first = StatsText.date(days.lowerBound)
            return days.lowerBound == days.upperBound ? first : "\(first) – \(StatsText.date(days.upperBound))"
        }
        return StatsRecap(
            title: title, dates: dates ?? "", total: money(summary.total), count: expenses(summary.count),
            perPerson: stats.perPerson.flatMap(money).map { String(localized: "\($0) per person", bundle: .ui) },
            rows: rows,
            categories: summary.categories.prefix(3).map {
                Category(id: $0.id, percent: summary.percent($0), amount: money($0.amount))
            })
    }
}
