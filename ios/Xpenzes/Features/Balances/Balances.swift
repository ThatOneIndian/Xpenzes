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

/// The same shape as the RPC's rows, for the saved screens (specs/saved-data.md).
extension PairDebt: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(groupID, forKey: .group_id)
        try c.encode(debtorID, forKey: .debtor_id)
        try c.encode(creditorID, forKey: .creditor_id)
        try c.encodeIfPresent(currency?.code, forKey: .currency)
        try c.encode(amount.description, forKey: .amount)
        try c.encode(amountUSD.description, forKey: .amount_usd)
        try c.encode(Dictionary(uniqueKeysWithValues: breakdown.map { ($0.key.code, $0.value.description) }), forKey: .breakdown)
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
    /// `value` gives a debt's worth in the home currency (`HomeConverter.value(_:)`: saved rates).
    static func summarize(
        _ debts: [PairDebt],
        for userID: UUID,
        value: (PairDebt) -> Decimal
    ) -> BalanceSummary {
        var summary = BalanceSummary()
        for debt in debts where debt.creditorID == userID || debt.debtorID == userID {
            let value = value(debt)
            summary.netByGroup[debt.groupID, default: 0] += debt.creditorID == userID ? value : -value
        }
        let threshold = Decimal(string: "0.005")!
        for net in summary.netByGroup.values {
            if net > threshold { summary.owed += net } else if net < -threshold { summary.owe += -net }
        }
        return summary
    }
}

/// One person's net with the user across every group (specs/home.md rule 5). + = they owe the user.
struct PersonNet: Identifiable, Equatable, Sendable {
    let id: UUID
    let net: Decimal
    let groupCount: Int
}

extension BalanceSummary {
    /// Rule 5: sums each open debt between the user and someone else, whatever the group, at its
    /// home-currency value (the same `value` as the totals). Rows under half a minor unit of the home
    /// currency are dropped; biggest first, ties by person id. The totals above stay group-netted.
    static func byPerson(_ debts: [PairDebt], for userID: UUID, home: Currency,
                         value: (PairDebt) -> Decimal) -> [PersonNet] {
        var net: [UUID: Decimal] = [:]
        var groups: [UUID: Set<UUID>] = [:]
        for debt in debts where debt.creditorID == userID || debt.debtorID == userID {
            let other = debt.creditorID == userID ? debt.debtorID : debt.creditorID
            guard other != userID else { continue }
            let amount = value(debt)
            net[other, default: 0] += debt.creditorID == userID ? amount : -amount
            groups[other, default: []].insert(debt.groupID)
        }
        let threshold = Decimal(5) / (currencyFactor(home) * 10)
        return net.filter { abs($0.value) >= threshold }
            .map { PersonNet(id: $0.key, net: $0.value, groupCount: groups[$0.key]?.count ?? 0) }
            .sorted { abs($0.net) != abs($1.net) ? abs($0.net) > abs($1.net) : $0.id.uuidString < $1.id.uuidString }
    }

    private static func currencyFactor(_ currency: Currency) -> Decimal {
        var factor = Decimal(1)
        for _ in 0..<currency.decimals { factor *= 10 }
        return factor
    }
}
