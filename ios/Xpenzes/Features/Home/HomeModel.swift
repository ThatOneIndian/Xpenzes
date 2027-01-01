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
                .first { !$0.isEmpty }.map { (row.id, MemberName.full($0)) }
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
        struct PaidRow: Decodable, Sendable {
            let amount: String?; let currency: String?; let exchange_rate_to_usd: String?; let payers: [PayerRow]?
            /// multiple-payers.md rule 7: only what this person paid.
            func paid(by user: UUID) -> Decimal? {
                let several = PayerRow.parse(payers)
                return several.isEmpty ? Money.parse(amount) : several.first { $0.userID == user }?.amount
            }
        }
        struct ShareRow: Decodable, Sendable {
            struct Expense: Decodable, Sendable {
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
        async let paidRows: [PaidRow] = Paging.all { from, to in
            try await Backend.client.from("expenses")
                .select("amount::text, currency, exchange_rate_to_usd::text, payers").eq("paid_by", value: userID)
                .eq("is_pending", value: false)
                .order("id", ascending: true).range(from: from, to: to)
                .execute().value
        }
        // Expenses someone else paid most of and the user paid part of (never pending).
        async let paidPartRows: [PaidRow] = Paging.all { from, to in
            try await Backend.client.from("expenses")
                .select("amount::text, currency, exchange_rate_to_usd::text, payers").neq("paid_by", value: userID)
                .contains("payers", value: "[{\"user_id\":\"\(userID.uuidString.lowercased())\"}]")
                .order("id", ascending: true).range(from: from, to: to)
                .execute().value
        }
        async let shareRows: [ShareRow] = Paging.all { from, to in
            try await Backend.client.from("expense_splits")
                .select("amount_owed::text, expenses!inner(currency, exchange_rate_to_usd::text, category, description, created_at)")
                .eq("user_id", value: userID)
                .eq("expenses.is_pending", value: false)
                .order("id", ascending: true).range(from: from, to: to)
                .execute().value
        }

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

    static func load(userID: UUID) async throws -> HomeData {
        try await Backend.requireSession()
        async let name = firstName(userID: userID)
        async let groups = hasAcceptedGroups(userID: userID)
        async let debts = BalancesAPI.pairDebts()
        async let activity = HomeAPI.activity(userID: userID)
        // Best effort: Home still loads if this fails.
        async let pending = try? toFinalize(userID: userID)
        // Only the names wait for another answer; everything else is requested at once.
        let loadedDebts = try await debts
        let others = Set(loadedDebts.flatMap { [$0.debtorID, $0.creditorID] }).subtracting([userID])
        // Best effort too: a missing name shows "Someone" rather than failing Home.
        let found = try? await names(Array(others))
        return HomeData(firstName: try await name, hasGroups: try await groups, debts: loadedDebts,
                        activity: try await activity, names: found ?? [:], toFinalize: await pending ?? [])
    }
}

/// Everything Home loads, and what is saved for the next start (specs/saved-data.md).
struct HomeData: Equatable, Sendable {
    var firstName = ""
    var hasGroups = false
    var debts: [PairDebt] = []
    var activity = MyExpenseActivity()
    /// Names for everyone the user has an open debt with (rule 5).
    var names: [UUID: String] = [:]
    /// pending-expenses.md rule 8.
    var toFinalize: [PendingItem] = []
}

/// `HomeData` as written to the phone, with money as text.
struct SavedHome: Codable, Sendable {
    struct Paid: Codable { let amount: MoneyText; let currency: Currency; let rate: MoneyText? }
    struct Share: Codable {
        let amount: MoneyText
        let currency: Currency
        let category: String?
        let description: String?
        let createdAt: Date
        let rate: MoneyText?
    }
    struct Pending: Codable {
        let id: Int
        let groupID: UUID
        let groupName: String?
        let description: String
        let amount: MoneyText
        let currency: Currency
    }

    let firstName: String
    let hasGroups: Bool
    let debts: [PairDebt]
    let paid: [Paid]
    let shares: [Share]
    let names: [UUID: String]
    let toFinalize: [Pending]

    init(_ data: HomeData) {
        firstName = data.firstName
        hasGroups = data.hasGroups
        debts = data.debts
        paid = data.activity.paid.map { Paid(amount: MoneyText($0.amount), currency: $0.currency, rate: $0.rateToUSD.map(MoneyText.init)) }
        shares = data.activity.shares.map {
            Share(amount: MoneyText($0.amount), currency: $0.currency, category: $0.category, description: $0.description,
                  createdAt: $0.createdAt, rate: $0.rateToUSD.map(MoneyText.init))
        }
        names = data.names
        toFinalize = data.toFinalize.map {
            Pending(id: $0.id, groupID: $0.groupID, groupName: $0.groupName, description: $0.description,
                    amount: MoneyText($0.amount), currency: $0.currency)
        }
    }

    var data: HomeData {
        var activity = MyExpenseActivity()
        activity.paid = paid.map { .init(amount: $0.amount.value, currency: $0.currency, rateToUSD: $0.rate?.value) }
        activity.shares = shares.map {
            .init(amount: $0.amount.value, currency: $0.currency, category: $0.category, description: $0.description,
                  createdAt: $0.createdAt, rateToUSD: $0.rate?.value)
        }
        let pending = toFinalize.map {
            PendingItem(id: $0.id, groupID: $0.groupID, groupName: $0.groupName, description: $0.description,
                        amount: $0.amount.value, currency: $0.currency)
        }
        return HomeData(firstName: firstName, hasGroups: hasGroups, debts: debts, activity: activity, names: names, toFinalize: pending)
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
    private(set) var data = HomeData()
    /// Set while `data` is what an earlier run saved; nil once fresh data arrived.
    private(set) var saved: SavedState?
    /// The account the data above belongs to.
    private(set) var userID: UUID?
    /// Bumped by every load, so a slower, older load can't overwrite a newer one.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let fetch: @Sendable (UUID) async throws -> HomeData
    @ObservationIgnored private let savedScreens: SavedScreens

    private static let screen = "home"

    init(fetch: @escaping @Sendable (UUID) async throws -> HomeData = { try await HomeAPI.load(userID: $0) },
         savedScreens: SavedScreens = .shared) {
        self.fetch = fetch
        self.savedScreens = savedScreens
    }

    /// Shows this account's saved data at once, if there is any. Does nothing when its data is already here.
    func open(userID: UUID) {
        guard userID != self.userID else { return }
        // Another account: never show the previous one's data, not even while loading.
        self.userID = userID
        let stored = savedScreens.read(SavedHome.self, screen: Self.screen, userID: userID)
        data = stored?.data.data ?? HomeData()
        saved = stored.map { SavedState(savedAt: $0.savedAt) }
        phase = stored == nil ? .loading : .loaded
    }

    func load(userID: UUID) async {
        open(userID: userID)
        if case .failed = phase { phase = .loading }
        if saved?.failed == true { saved?.failed = false } // only then: any write redraws the screen
        generation += 1
        let current = generation
        let ticket = savedScreens.ticket
        do {
            let fresh = try await fetch(userID)
            guard current == generation, self.userID == userID else { return }
            data = fresh
            saved = nil
            phase = .loaded
            savedScreens.save(SavedHome(fresh), screen: Self.screen, userID: userID, ticket: ticket)
        } catch is CancellationError {
            return
        } catch {
            guard current == generation, self.userID == userID else { return }
            // Keep showing the last good data on a failed refresh.
            if phase == .loaded { saved?.failed = true } else { phase = .failed(AuthAPIError.from(error).userMessage) }
        }
    }
}
