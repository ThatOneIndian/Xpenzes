import Foundation

/// Pure numbers for a group's spending summary (specs/group-summary.md,
/// shared/fixtures/groupSummary.json). All amounts are in the home currency, rounded to `scale`.
struct SpendingSummary: Equatable {
    struct Person: Equatable, Identifiable {
        let id: UUID
        let paid: Decimal
        let share: Decimal
        /// Not in the group any more (rule 4.4).
        let isFormer: Bool
        /// Rounded paid − rounded share (rule 4.3).
        var net: Decimal { paid - share }
    }

    struct CategoryRow: Equatable, Identifiable {
        let id: String
        let amount: Decimal
    }

    enum Period: String, CaseIterable, Identifiable {
        case all, month, custom
        var id: String { rawValue }
    }

    var total: Decimal = 0
    /// Counted expenses (rule 3).
    var count = 0
    /// Pending, non-settlement expenses in the period (rule 6).
    var pendingCount = 0
    var people: [Person] = []
    var categories: [CategoryRow] = []

    /// Whole percent of the total (rule 5); 0 when nothing was spent.
    func percent(_ row: CategoryRow) -> Int {
        guard total > 0 else { return 0 }
        let value = Money.round(row.amount * 100 / total, scale: 0)
        return NSDecimalNumber(decimal: value).intValue
    }

    /// Rule 1: what the summary counts.
    static func isCounted(_ expense: GroupExpense, since: Date?, until: Date? = nil) -> Bool {
        !expense.isSettlement && !expense.isPending && inPeriod(expense, since: since, until: until)
    }

    private static func inPeriod(_ expense: GroupExpense, since: Date?, until: Date?) -> Bool {
        (since.map { expense.createdAt >= $0 } ?? true) && (until.map { expense.createdAt < $0 } ?? true)
    }

    /// - Parameters:
    ///   - members: current members, in the group's member order.
    ///   - since: start of the period; nil is all time.
    ///   - until: end of the period, not included; nil is open (rule 8).
    ///   - scale: the home currency's decimals.
    ///   - toHome: an amount of this expense (its total or a share), in the home currency.
    static func compute(
        expenses: [GroupExpense],
        shares: [ExpenseShare],
        members: [UUID],
        since: Date?,
        until: Date? = nil,
        scale: Int,
        toHome: (GroupExpense, Decimal) -> Decimal
    ) -> SpendingSummary {
        var summary = SpendingSummary()
        let counted = expenses.filter { isCounted($0, since: since, until: until) }
        summary.count = counted.count
        summary.pendingCount = expenses.filter { !$0.isSettlement && $0.isPending && inPeriod($0, since: since, until: until) }.count

        var total: Decimal = 0
        var paid: [UUID: Decimal] = [:]
        var owed: [UUID: Decimal] = [:]
        var byCategory: [String: Decimal] = [:]
        var countedByID: [Int: GroupExpense] = [:]
        for expense in counted {
            let value = toHome(expense, expense.amount)
            total += value
            for payer in expense.paidAmounts { paid[payer.userID, default: 0] += toHome(expense, payer.amount) }
            byCategory[expense.category ?? "general", default: 0] += value
            countedByID[expense.id] = expense
        }
        for share in shares {
            guard let expense = countedByID[share.expenseID] else { continue }
            owed[share.userID, default: 0] += toHome(expense, share.amount)
        }
        summary.total = Money.round(total, scale: scale)

        // Rule 4.4-4.5: members always; anyone else only with something to show.
        let memberSet = Set(members)
        let former = Set(paid.keys).union(owed.keys).subtracting(memberSet)
            .sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() }
        let rows = (members + former).enumerated().compactMap { index, id -> (Person, Int)? in
            let person = Person(id: id, paid: Money.round(paid[id] ?? 0, scale: scale),
                                share: Money.round(owed[id] ?? 0, scale: scale), isFormer: !memberSet.contains(id))
            if person.isFormer && person.paid == 0 && person.share == 0 { return nil }
            return (person, index)
        }
        summary.people = rows.sorted { $0.0.share != $1.0.share ? $0.0.share > $1.0.share : $0.1 < $1.1 }.map(\.0)

        // Rule 5: hide rows that round to zero; ties in the standard category order.
        let order = ExpenseCategory.all.map(\.id)
        let rank = { (id: String) in order.firstIndex(of: id) ?? order.count }
        summary.categories = byCategory
            .map { CategoryRow(id: $0.key, amount: Money.round($0.value, scale: scale)) }
            .filter { $0.amount != 0 }
            .sorted { $0.amount != $1.amount ? $0.amount > $1.amount : (rank($0.id), $0.id) < (rank($1.id), $1.id) }
        return summary
    }

    /// One line of "How is this calculated?" (rule 31): a counted expense and my part of it.
    struct Part: Equatable, Identifiable {
        let expense: GroupExpense
        let amount: Decimal
        let share: Decimal
        var id: Int { expense.id }
    }

    /// Rule 31: the counted expenses, newest first, each rounded on its own.
    static func parts(
        expenses: [GroupExpense],
        shares: [ExpenseShare],
        me: UUID?,
        since: Date?,
        until: Date? = nil,
        scale: Int,
        toHome: (GroupExpense, Decimal) -> Decimal
    ) -> [Part] {
        var mine: [Int: Decimal] = [:]
        for share in shares where share.userID == me { mine[share.expenseID, default: 0] += share.amount }
        return expenses.filter { isCounted($0, since: since, until: until) }
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
            .map { expense in
                Part(expense: expense, amount: Money.round(toHome(expense, expense.amount), scale: scale),
                     share: Money.round(toHome(expense, mine[expense.id] ?? 0), scale: scale))
            }
    }
}
