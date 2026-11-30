import Foundation
import Observation
import Supabase

enum HomeAPI {
    static func firstName(userID: UUID) async throws -> String {
        struct Row: Decodable { let full_name: String?; let username: String? }
        let row: Row = try await Backend.client.from("profiles")
            .select("full_name, username").eq("id", value: userID).single()
            .execute().value
        let name = [row.full_name, row.username].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? "there"
        return String(name.split(separator: " ").first ?? "there")
    }

    /// Display names for the people on the "By person" card (rule 5). Missing rows are left out.
    static func names(_ ids: [UUID]) async throws -> [UUID: String] {
        guard !ids.isEmpty else { return [:] }
        struct Row: Decodable { let id: UUID; let full_name: String?; let username: String? }
        let rows: [Row] = try await Backend.client.from("profiles")
            .select("id, full_name, username").in("id", values: ids.map(\.uuidString))
            .execute().value
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            [row.full_name, row.username].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }.map { (row.id, $0) }
        })
    }

    static func hasAcceptedGroups(userID: UUID) async throws -> Bool {
        struct Row: Decodable { let group_id: UUID }
        let rows: [Row] = try await Backend.client.from("group_members")
            .select("group_id").eq("user_id", value: userID).eq("status", value: "accepted").limit(1)
            .execute().value
        return !rows.isEmpty
    }

    /// Expenses the user paid and the user's shares. RLS limits both to accepted groups.
    /// Money is selected as text (`::text`) so it never passes through Double.
    static func activity(userID: UUID) async throws -> MyExpenseActivity {
        struct PaidRow: Decodable { let amount: String?; let currency: String?; let exchange_rate_to_usd: String? }
        struct ShareRow: Decodable {
            struct Expense: Decodable {
                let currency: String?
                let exchange_rate_to_usd: String?
                let category: String?
                let description: String?
                let created_at: Date
            }
            let amount_owed: String?
            let expenses: Expense
        }
        async let paidRows: [PaidRow] = Backend.client.from("expenses")
            .select("amount::text, currency, exchange_rate_to_usd::text").eq("paid_by", value: userID)
            .execute().value
        async let shareRows: [ShareRow] = Backend.client.from("expense_splits")
            .select("amount_owed::text, expenses!inner(currency, exchange_rate_to_usd::text, category, description, created_at)")
            .eq("user_id", value: userID)
            .execute().value

        var activity = MyExpenseActivity()
        activity.paid = try await paidRows.compactMap { row in
            Money.parse(row.amount).map {
                .init(amount: $0, currency: Currency(code: row.currency), rateToUSD: Money.parse(row.exchange_rate_to_usd))
            }
        }
        activity.shares = try await shareRows.compactMap { row in
            Money.parse(row.amount_owed).map {
                .init(amount: $0, currency: Currency(code: row.expenses.currency), category: row.expenses.category,
                      description: row.expenses.description, createdAt: row.expenses.created_at,
                      rateToUSD: Money.parse(row.expenses.exchange_rate_to_usd))
            }
        }
        return activity
    }
}

@Observable @MainActor
final class HomeModel {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    private(set) var phase: Phase = .loading
    private(set) var firstName = ""
    private(set) var hasGroups = false
    private(set) var debts: [PairDebt] = []
    private(set) var activity = MyExpenseActivity()
    /// Names for everyone the user has an open debt with (rule 5).
    private(set) var names: [UUID: String] = [:]

    func load(userID: UUID) async {
        if case .failed = phase { phase = .loading }
        do {
            async let name = HomeAPI.firstName(userID: userID)
            async let groups = HomeAPI.hasAcceptedGroups(userID: userID)
            async let debts = BalancesAPI.pairDebts()
            async let activity = HomeAPI.activity(userID: userID)
            (firstName, hasGroups, self.debts, self.activity) = try await (name, groups, debts, activity)
            let others = Set(self.debts.flatMap { [$0.debtorID, $0.creditorID] }).subtracting([userID])
            // Best effort: a missing name shows "Someone" rather than failing Home.
            if let found = try? await HomeAPI.names(Array(others)) { names = found }
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            // Keep showing the last good data on a failed refresh.
            if phase != .loaded { phase = .failed(AuthAPIError.from(error).userMessage) }
        }
    }
}
