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
            .first { !$0.isEmpty } ?? String(localized: "there", bundle: .ui)
        return name.split(separator: " ").first.map(String.init) ?? String(localized: "there", bundle: .ui)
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
        struct PaidRow: Decodable {
            let amount: String?; let currency: String?; let exchange_rate_to_usd: String?; let payers: [PayerRow]?
            /// multiple-payers.md rule 7: only what this person paid.
            func paid(by user: UUID) -> Decimal? {
                let several = PayerRow.parse(payers)
                return several.isEmpty ? Money.parse(amount) : several.first { $0.userID == user }?.amount
            }
        }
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
        // pending-expenses.md rule 2: pending expenses aren't counted until finalized.
        async let paidRows: [PaidRow] = Backend.client.from("expenses")
            .select("amount::text, currency, exchange_rate_to_usd::text, payers").eq("paid_by", value: userID)
            .eq("is_pending", value: false)
            .execute().value
        // Expenses someone else paid most of and the user paid part of (never pending).
        async let paidPartRows: [PaidRow] = Backend.client.from("expenses")
            .select("amount::text, currency, exchange_rate_to_usd::text, payers").neq("paid_by", value: userID)
            .contains("payers", value: "[{\"user_id\":\"\(userID.uuidString.lowercased())\"}]")
            .execute().value
        async let shareRows: [ShareRow] = Backend.client.from("expense_splits")
            .select("amount_owed::text, expenses!inner(currency, exchange_rate_to_usd::text, category, description, created_at)")
            .eq("user_id", value: userID)
            .eq("expenses.is_pending", value: false)
            .execute().value

        var activity = MyExpenseActivity()
        activity.paid = try await (paidRows + paidPartRows).compactMap { row in
            row.paid(by: userID).map {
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

    /// pending-expenses.md rule 8: pending expenses the user paid or added, newest first.
    static func toFinalize(userID: UUID) async throws -> [PendingItem] {
        struct Row: Decodable {
            struct Group: Decodable { let name: String?; let is_direct: Bool? }
            let id: Int
            let group_id: UUID
            let description: String?
            let amount: String?
            let currency: String?
            let groups: Group?
        }
        let rows: [Row] = try await Backend.client.from("expenses")
            .select("id, group_id, description, amount::text, currency, groups(name, is_direct)")
            .eq("is_pending", value: true)
            .or("paid_by.eq.\(userID),created_by.eq.\(userID)")
            .order("created_at", ascending: false)
            .execute().value
        return rows.compactMap { row in
            Money.parse(row.amount).map {
                PendingItem(id: row.id, groupID: row.group_id, groupName: row.groups?.is_direct == true ? nil : row.groups?.name,
                            description: row.description ?? "", amount: $0, currency: Currency(code: row.currency))
            }
        }
    }
}

/// One row of Home's "To finalize" card.
struct PendingItem: Identifiable, Equatable, Sendable {
    let id: Int
    let groupID: UUID
    /// nil for a direct (1:1) group.
    let groupName: String?
    let description: String
    let amount: Decimal
    let currency: Currency
}

@Observable @MainActor
final class HomeModel {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    private(set) var phase: Phase = .loading
    private(set) var firstName = ""
    private(set) var hasGroups = false
    private(set) var debts: [PairDebt] = []
    private(set) var activity = MyExpenseActivity()
    /// pending-expenses.md rule 8.
    private(set) var toFinalize: [PendingItem] = []
    /// Names for everyone the user has an open debt with (rule 5).
    private(set) var names: [UUID: String] = [:]
    /// The account the data above belongs to.
    private(set) var userID: UUID?
    /// Bumped by every load, so a slower, older load can't overwrite a newer one.
    @ObservationIgnored private var generation = 0

    func load(userID: UUID) async {
        if userID != self.userID {
            // Another account: never show the previous one's data, not even while loading.
            self.userID = userID
            (phase, firstName, hasGroups, debts, activity, names) = (.loading, "", false, [], MyExpenseActivity(), [:])
            toFinalize = []
        } else if case .failed = phase {
            phase = .loading
        }
        generation += 1
        let current = generation
        do {
            async let name = HomeAPI.firstName(userID: userID)
            async let groups = HomeAPI.hasAcceptedGroups(userID: userID)
            async let debts = BalancesAPI.pairDebts()
            async let activity = HomeAPI.activity(userID: userID)
            // Best effort: Home still loads if this fails.
            async let pending = try? HomeAPI.toFinalize(userID: userID)
            // Only the names wait for another answer; everything else is requested at once.
            let loadedDebts = try await debts
            let others = Set(loadedDebts.flatMap { [$0.debtorID, $0.creditorID] }).subtracting([userID])
            // Best effort too: a missing name shows "Someone" rather than failing Home.
            let found = try? await HomeAPI.names(Array(others))
            let loaded = try await (name, groups, activity)
            let waiting = await pending
            guard current == generation, self.userID == userID else { return }
            toFinalize = waiting ?? []
            self.debts = loadedDebts
            (firstName, hasGroups, self.activity) = loaded
            names = found ?? [:]
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            guard current == generation, self.userID == userID else { return }
            // Keep showing the last good data on a failed refresh.
            if phase != .loaded { phase = .failed(AuthAPIError.from(error).userMessage) }
        }
    }
}
