import Foundation

/// What one of several payers paid (specs/multiple-payers.md).
struct ExpensePayer: Equatable, Sendable {
    let userID: UUID
    let amount: Decimal
}

/// One entry of `expenses.payers`. The amount is text, so it never passes through Double.
struct PayerRow: Codable, Equatable, Sendable {
    let user_id: UUID
    let amount_paid: String

    /// Empty for an expense with one payer.
    static func parse(_ rows: [PayerRow]?) -> [ExpensePayer] {
        (rows ?? []).compactMap { row in Money.parse(row.amount_paid).map { ExpensePayer(userID: row.user_id, amount: $0) } }
    }
}

/// Several people paying for one expense: rules 2-3, shared/fixtures/payers.json.
enum Payers {
    struct Entry: Equatable { let id: String; let amount: Decimal }

    enum Problem: Error, Equatable {
        case invalid
        case unbalanced(remaining: Decimal, currency: Currency)

        var title: String { String(localized: "Check Who Paid", bundle: .ui) }
        var message: String {
            switch self {
            case .invalid: String(localized: "Paid amounts must be valid numbers.", bundle: .ui)
            case .unbalanced(let remaining, let currency):
                String(localized: "The amounts paid don't add up to the total. Remaining: \(Money.format(remaining, currency))", bundle: .ui)
            }
        }
    }

    /// `payers` is empty when one person paid it all.
    struct Resolved: Equatable { let paidBy: String; let payers: [Entry] }

    /// What's left of the total for the line under the fields; invalid amounts count as 0.
    static func remaining(_ texts: [String: String], members: [String], total: Decimal, currency: Currency) -> Decimal {
        members.reduce(total) { $0 - Money.round(max(0, Money.parseInput(texts[$1]) ?? 0), to: currency) }
    }

    static func resolve(_ texts: [String: String], members: [String], total: Decimal, currency: Currency) -> Result<Resolved, Problem> {
        var payers: [Entry] = []
        for id in members {
            let raw = (texts[id] ?? "").trimmingCharacters(in: .whitespaces)
            if raw.isEmpty { continue }
            guard let value = Money.parseInput(raw), value >= 0 else { return .failure(.invalid) }
            let amount = Money.round(value, to: currency)
            if amount > 0 { payers.append(Entry(id: id, amount: amount)) }
        }
        let left = total - payers.reduce(0) { $0 + $1.amount }
        guard left == 0, var main = payers.first else { return .failure(.unbalanced(remaining: left, currency: currency)) }
        // Only a bigger amount replaces it: ties go to the earlier member.
        for payer in payers where payer.amount > main.amount { main = payer }
        return .success(Resolved(paidBy: main.id, payers: payers.count > 1 ? payers : []))
    }
}
