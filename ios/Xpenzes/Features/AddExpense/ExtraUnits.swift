import Foundation
import Supabase

/// specs/add-expense.md rule 18 (shared/fixtures/extraUnits.json): who takes the extra cent of an
/// uneven split next. `byCurrency` is, per currency code, how many minor units each member has paid
/// above (+) or below (-) their exact share in this group so far.
struct ExtraUnits: Equatable, Sendable {
    var byCurrency: [String: [String: Decimal]] = [:]

    /// `ids` (in member order) with whoever is furthest behind first; ties keep their order.
    func turnOrder(_ ids: [String], currency: Currency) -> [String] {
        guard let extras = byCurrency[currency.code] else { return ids }
        return ids.enumerated().sorted { a, b in
            let x = extras[a.element] ?? 0, y = extras[b.element] ?? 0
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }

    /// Best effort: without it (offline), the turn falls back to member order. An edited expense
    /// leaves itself out.
    static func load(groupID: UUID, excluding expenseID: Int? = nil) async -> ExtraUnits {
        struct Params: Encodable { let p_group_id: UUID; let p_exclude_expense_id: Int? }
        struct Row: Decodable { let user_id: UUID; let currency: String; let extra: String }
        let rows: [Row]? = try? await Backend.client.rpc("get_extra_units", params: Params(
            p_group_id: groupID, p_exclude_expense_id: expenseID)).execute().value
        var result = ExtraUnits()
        for row in rows ?? [] {
            result.byCurrency[row.currency, default: [:]][row.user_id.uuidString] =
                Decimal(string: row.extra, locale: Locale(identifier: "en_US_POSIX"))
        }
        return result
    }
}

/// The equal shares of the expense being edited; kept while its people and total stay the same (rule 18.4).
struct SavedEqualShares: Equatable, Sendable {
    let currency: Currency
    let units: [String: Int]

    func matches(involved: Set<String>, totalUnits: Int, currency: Currency) -> Bool {
        currency == self.currency && involved == Set(units.keys) && totalUnits == units.values.reduce(0, +)
    }
}
