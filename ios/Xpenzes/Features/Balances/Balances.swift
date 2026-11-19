import Foundation
import Supabase

/// One open debt between two people in a group, as returned by the `get_pair_debts` RPC.
struct PairDebt: Equatable, Sendable, Identifiable {
    let groupID: UUID
    let debtorID: UUID
    let creditorID: UUID
    /// nil when several currencies are mixed; then `amount` is in USD.
    let currency: Currency?
    let amount: Decimal
    let amountUSD: Decimal
    /// Open net per original currency, from the debtor's side.
    let breakdown: [Currency: Decimal]

    var id: String { "\(groupID)|\(debtorID)|\(creditorID)" }

    /// The currency `amount` is in.
    var amountCurrency: Currency { currency ?? .usd }
}

extension PairDebt: Decodable {
    private enum CodingKeys: String, CodingKey {
        case group_id, debtor_id, creditor_id, currency, amount, amount_usd, breakdown
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groupID = try c.decode(UUID.self, forKey: .group_id)
        debtorID = try c.decode(UUID.self, forKey: .debtor_id)
        creditorID = try c.decode(UUID.self, forKey: .creditor_id)
        currency = try c.decodeIfPresent(String.self, forKey: .currency).map { Currency(code: $0) }
        // Money arrives as text from the RPC so it never passes through Double.
        guard let amount = Money.parse(try c.decode(String.self, forKey: .amount)) else {
            throw DecodingError.dataCorruptedError(forKey: .amount, in: c, debugDescription: "not a decimal")
        }
        self.amount = amount
        amountUSD = Money.parse(try c.decodeIfPresent(String.self, forKey: .amount_usd)) ?? amount
        let raw = try c.decodeIfPresent([String: String].self, forKey: .breakdown) ?? [:]
        breakdown = raw.reduce(into: [:]) { result, item in
            if let value = Money.parse(item.value) { result[Currency(code: item.key)] = value }
        }
    }
}

enum BalancesAPI {
    /// Open debts in the caller's groups (all of them when `groupIDs` is nil).
    static func pairDebts(groupIDs: [UUID]? = nil) async throws -> [PairDebt] {
        struct Params: Encodable { let p_group_ids: [UUID]? }
        return try await Backend.client
            .rpc("get_pair_debts", params: Params(p_group_ids: groupIDs))
            .execute().value
    }
}

/// One person's totals in their home currency (specs/balances.md rule 4).
struct BalanceSummary: Equatable {
    var owed: Decimal = 0
    var owe: Decimal = 0
    var netByGroup: [UUID: Decimal] = [:]

    /// Groups are netted first: owed €10 and owing €4 in one group counts as owed €6.
    /// `toHome` converts an amount (in a currency, nil = USD) to the home currency.
    static func summarize(
        _ debts: [PairDebt],
        for userID: UUID,
        toHome: (Decimal, Currency?) -> Decimal
    ) -> BalanceSummary {
        var summary = BalanceSummary()
        for debt in debts where debt.creditorID == userID || debt.debtorID == userID {
            let value = toHome(debt.amount, debt.currency)
            summary.netByGroup[debt.groupID, default: 0] += debt.creditorID == userID ? value : -value
        }
        let threshold = Decimal(string: "0.005")!
        for net in summary.netByGroup.values {
            if net > threshold { summary.owed += net } else if net < -threshold { summary.owe += -net }
        }
        return summary
    }
}
