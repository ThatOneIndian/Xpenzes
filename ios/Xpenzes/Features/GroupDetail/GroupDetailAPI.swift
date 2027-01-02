import Foundation
import Supabase

struct GroupInfo: Equatable, Sendable {
    let id: UUID
    var name: String
    var description: String?
    let createdBy: UUID?
    let isDirect: Bool
    var inviteCode: String?
}

enum MemberName {
    /// First word of the name; exactly "Deleted user" (a deleted account) reads the localized
    /// "Deleted user". Nil when there is no name.
    static func first(_ fullName: String?) -> String? {
        if fullName == "Deleted user" { return String(localized: "Deleted user", bundle: .ui) }
        return fullName?.nilIfBlank?.split(separator: " ").first.map(String.init)
    }

    /// The whole name, with a deleted account's translated.
    static func full(_ fullName: String) -> String {
        fullName == "Deleted user" ? String(localized: "Deleted user", bundle: .ui) : fullName
    }
}

struct GroupMember: Identifiable, Equatable, Sendable {
    /// group_members row id (used to remove the member).
    let id: Int
    let userID: UUID
    let fullName: String
    /// The whole name to show; a deleted account's is translated.
    var displayName: String { MemberName.full(fullName) }
    var firstName: String { MemberName.first(fullName) ?? String(localized: "Someone", bundle: .ui) }
}

struct GroupExpense: Identifiable, Equatable, Sendable {
    let id: Int
    let paidBy: UUID?
    let description: String
    let amount: Decimal
    let currency: Currency
    let category: String?
    let receiptPath: String?
    let createdAt: Date
    var rateToUSD: Decimal? = nil
    /// Who added it (`expenses.created_by`); the payer for expenses saved before it existed.
    var createdBy: UUID? = nil
    /// Comments on it (`expense_comments(count)`); the row's bubble shows when above 0.
    var commentCount: Int = 0
    /// specs/pending-expenses.md: the amount is a quote, left out of balances until finalized.
    var isPending = false
    /// The quote, kept after finalizing ("Quoted ¥12000"); nil for ordinary expenses.
    var quotedAmount: Decimal? = nil
    /// specs/multiple-payers.md: two or more payers, `paidBy` being the main one; empty when
    /// `paidBy` paid it all.
    var payers: [ExpensePayer] = []

    /// What each payer paid, whether one or several.
    var paidAmounts: [ExpensePayer] {
        payers.isEmpty ? paidBy.map { [ExpensePayer(userID: $0, amount: amount)] } ?? [] : payers
    }
    func isPayer(_ user: UUID?) -> Bool { user != nil && paidAmounts.contains { $0.userID == user } }
    /// specs/expense-notes.md: optional free text; nil when there is none.
    var note: String? = nil

    var isSettlement: Bool { HomeStats.isSettlement(category: category, description: description) }
}

struct ExpenseShare: Equatable, Sendable {
    let expenseID: Int
    let userID: UUID
    let amount: Decimal
}

struct GroupDetailData: Equatable, Sendable {
    var info: GroupInfo
    var members: [GroupMember] = []
    var expenses: [GroupExpense] = []
    var shares: [ExpenseShare] = []
    var debts: [PairDebt] = []
    /// People on this group's expenses who aren't members any more (leave-group.md rule 6).
    var formerMembers: [GroupMember] = []

    /// Members, then former members: for names on expenses, shares and CSV.
    var people: [GroupMember] { members + formerMembers }
}

/// A `friends` row involving me (either direction).
struct FriendLink: Equatable, Sendable {
    let id: Int
    let userID: UUID
    let friendID: UUID
    let status: String
}

/// Where I stand with another group member (group-detail rule 5, friends.md).
enum MemberFriendState: Equatable, Sendable {
    case notFriends
    case requested                 // I sent a request that's still pending
    case incoming(requestID: Int)  // they sent me one; I can accept it here
    case friends
}

enum GroupDetailAPI {
    /// The server shows me no such group: it was deleted, or I'm not in it.
    struct NotVisible: Error {}

    /// One `expenses` row of the group detail select.
    struct ExpenseRow: Decodable {
        struct CommentCount: Decodable { let count: Int }
        struct Share: Decodable { let user_id: UUID?; let amount_owed: String? }
        let id: Int
        let paid_by: UUID?
        let created_by: UUID?
        let description: String?
        let amount: String?
        let currency: String?
        let category: String?
        let receipt_path: String?
        let created_at: Date
        let exchange_rate_to_usd: String?
        let is_pending: Bool?
        let quoted_amount: String?
        let payers: [PayerRow]?
        let note: String?
        /// `[{"count": 2}]`; empty or absent means none.
        let expense_comments: [CommentCount]?

        /// Comes with the expense, so the screen doesn't wait for a second request.
        let expense_splits: [Share]?

        var commentCount: Int { expense_comments?.first?.count ?? 0 }
        var shares: [ExpenseShare] {
            (expense_splits ?? []).compactMap { split in
                guard let user = split.user_id, let amount = Money.parse(split.amount_owed) else { return nil }
                return ExpenseShare(expenseID: id, userID: user, amount: amount)
            }
        }
    }

    /// My friendships and requests, both directions, to show each member's friend state.
    static func friendLinks(me: UUID) async throws -> [FriendLink] {
        struct Row: Decodable { let id: Int; let user_id: UUID; let friend_id: UUID; let status: String? }
        let rows: [Row] = try await Backend.client.from("friends").select("id, user_id, friend_id, status")
            .or("user_id.eq.\(me),friend_id.eq.\(me)").execute().value
        return rows.map { FriendLink(id: $0.id, userID: $0.user_id, friendID: $0.friend_id, status: $0.status ?? "pending") }
    }

    static func load(groupID: UUID) async throws -> GroupDetailData {
        struct InfoRow: Decodable {
            let name: String?
            let description: String?
            let created_by: UUID?
            let is_direct: Bool
            let invite_code: String?
        }
        struct MemberRow: Decodable {
            struct Profile: Decodable { let full_name: String? }
            let id: Int
            let user_id: UUID
            let profiles: Profile?
        }
        let client = Backend.client
        async let info: [InfoRow] = client.from("groups")
            .select("name, description, created_by, is_direct, invite_code").eq("id", value: groupID)
            .execute().value
        async let members: [MemberRow] = client.from("group_members")
            .select("id, user_id, profiles(full_name)").eq("group_id", value: groupID).eq("status", value: "accepted")
            .order("id", ascending: true) // oldest first (leave-group.md rule 3.2)
            .execute().value
        async let expenses: [ExpenseRow] = Paging.all { from, to in
            try await Backend.client.from("expenses")
            .select("id, paid_by, created_by, description, amount::text, currency, category, receipt_path, created_at, exchange_rate_to_usd::text, is_pending, quoted_amount::text, payers, note, expense_comments(count), expense_splits(user_id, amount_owed::text)")
            .eq("group_id", value: groupID).order("created_at", ascending: false)
            .order("id", ascending: false).range(from: from, to: to)
            .execute().value
        }
        async let debts = BalancesAPI.pairDebts(groupIDs: [groupID])

        guard let infoRow = try await info.first else { throw NotVisible() }
        var data = GroupDetailData(info: GroupInfo(
            id: groupID, name: infoRow.name?.nilIfBlank ?? String(localized: "Unnamed Group", bundle: .ui), description: infoRow.description?.nilIfBlank,
            createdBy: infoRow.created_by, isDirect: infoRow.is_direct, inviteCode: infoRow.invite_code))
        data.members = try await members.map {
            GroupMember(id: $0.id, userID: $0.user_id, fullName: $0.profiles?.full_name?.nilIfBlank ?? String(localized: "Unknown User", bundle: .ui))
        }
        let expenseRows = try await expenses
        data.expenses = expenseRows.compactMap { row in
            guard let amount = Money.parse(row.amount) else { return nil }
            return GroupExpense(id: row.id, paidBy: row.paid_by, description: row.description ?? "", amount: amount,
                                currency: Currency(code: row.currency), category: row.category,
                                receiptPath: row.receipt_path, createdAt: row.created_at,
                                rateToUSD: Money.parse(row.exchange_rate_to_usd), createdBy: row.created_by,
                                commentCount: row.commentCount, isPending: row.is_pending ?? false,
                                quotedAmount: Money.parse(row.quoted_amount), payers: PayerRow.parse(row.payers), note: row.note?.nilIfBlank)
        }
        // Only debts between current members (legacy behavior).
        let memberIDs = Set(data.members.map(\.userID))
        data.debts = try await debts.filter { memberIDs.contains($0.debtorID) && memberIDs.contains($0.creditorID) }

        data.shares = expenseRows.flatMap(\.shares)

        // leave-group.md rule 6: names of people who left (or were removed).
        let former = GroupDetailLogic.formerMemberIDs(data)
        if !former.isEmpty {
            struct ProfileRow: Decodable { let id: UUID; let full_name: String? }
            let rows: [ProfileRow] = try await client.from("profiles").select("id, full_name")
                .in("id", values: former.map { $0.uuidString.lowercased() }).execute().value
            data.formerMembers = rows.map {
                GroupMember(id: 0, userID: $0.id, fullName: $0.full_name?.nilIfBlank ?? String(localized: "Unknown User", bundle: .ui))
            }
        }
        return data
    }

    // MARK: Actions

    /// Rule 2: delete_expense returns the receipt path; removing the photo is best effort.
    static func deleteExpense(id: Int) async throws {
        let path: String? = try await Backend.client.rpc("delete_expense", params: ["p_expense_id": id]).execute().value
        if let path, !path.isEmpty { _ = try? await Backend.client.storage.from("receipts").remove(paths: [path]) }
    }

    /// undo-delete.md rule 8. False also when I can't see it any more (no longer a member).
    static func expenseExists(id: Int) async throws -> Bool {
        struct Row: Decodable { let id: Int }
        let rows: [Row] = try await Backend.client.from("expenses").select("id").eq("id", value: id).execute().value
        return !rows.isEmpty
    }

    /// Rule 3: owner only. The group and its photos are kept for a while (specs/deleted-groups.md).
    static func deleteGroup(id: UUID) async throws {
        try await Backend.client.rpc("delete_group", params: ["p_group_id": id]).execute()
    }

    /// `defaultCurrency` nil leaves it unchanged (specs/group-currency.md rule 7).
    static func update(groupID: UUID, name: String, description: String?, defaultCurrency: Currency? = nil) async throws {
        struct Update: Encodable { let name: String; let description: String?; let default_currency: String? }
        try await Backend.client.from("groups")
            .update(Update(name: name, description: description, default_currency: defaultCurrency?.code))
            .eq("id", value: groupID).execute()
    }

    static func resetInvite(groupID: UUID) async throws -> String {
        try await Backend.client.rpc("reset_group_invite", params: ["p_group_id": groupID]).execute().value
    }

    static func removeMember(rowID: Int) async throws {
        try await Backend.client.from("group_members").delete().eq("id", value: rowID).execute()
    }

    static func invite(friend: UUID, to groupID: UUID) async throws {
        struct Member: Encodable { let group_id: UUID; let user_id: UUID; let status: String }
        try await Backend.client.from("group_members")
            .insert(Member(group_id: groupID, user_id: friend, status: "pending")).execute()
    }

    /// Accepted friends who have no membership row in this group yet.
    static func friendsToInvite(userID: UUID, groupID: UUID) async throws -> [FriendProfile] {
        struct Row: Decodable { let user_id: UUID }
        async let friends = GroupsAPI.friends(userID: userID)
        async let existing: [Row] = Backend.client.from("group_members").select("user_id").eq("group_id", value: groupID)
            .execute().value
        let taken = Set(try await existing.map(\.user_id))
        return try await friends.filter { !taken.contains($0.id) }
    }

    /// Rule 5: a 1-hour signed URL from the private `receipts` bucket.
    static func receiptURL(path: String) async throws -> URL {
        try await Backend.client.storage.from("receipts").createSignedURL(path: path, expiresIn: 3600)
    }
}

/// Pure helpers for the group screen.
enum GroupDetailLogic {
    /// leave-group.md rule 6: payers, creators and people with shares who aren't members now.
    static func formerMemberIDs(_ data: GroupDetailData) -> [UUID] {
        let members = Set(data.members.map(\.userID))
        var seen = Set<UUID>()
        let ids = data.expenses.flatMap { e in e.paidAmounts.map(\.userID) + [e.createdBy].compactMap { $0 } } + data.shares.map(\.userID)
        return ids.filter { !members.contains($0) && seen.insert($0).inserted }
    }

    /// Rule 5: friends win; then a request they sent me (acceptable here); then one I sent.
    /// nil for me (or when signed out).
    /// Rule 5: no friend control for a deleted account.
    static func friendState(me: UUID?, member: GroupMember, links: [FriendLink]) -> MemberFriendState? {
        member.isDeletedUser ? nil : friendState(me: me, other: member.userID, links: links)
    }

    static func friendState(me: UUID?, other: UUID, links: [FriendLink]) -> MemberFriendState? {
        guard let me, other != me else { return nil }
        let between = links.filter { ($0.userID == me && $0.friendID == other) || ($0.userID == other && $0.friendID == me) }
        if between.contains(where: { $0.status == "accepted" }) { return .friends }
        if let incoming = between.first(where: { $0.userID == other }) { return .incoming(requestID: incoming.id) }
        if between.contains(where: { $0.userID == me }) { return .requested }
        return .notFriends
    }

    /// Search matches description, payer name or category label; the chip narrows by category.
    static func filter(_ expenses: [GroupExpense], members: [GroupMember], query: String, category: String?) -> [GroupExpense] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return expenses.filter { expense in
            if let category, (expense.category ?? "general") != category { return false }
            guard !q.isEmpty else { return true }
            let payers = expense.paidAmounts.compactMap { p in members.first { $0.userID == p.userID }?.fullName }.joined(separator: " ")
            return "\(expense.description) \(payers) \(ExpenseCategory.of(expense.category).label)".lowercased().contains(q)
        }
    }

    /// Filter chips: only categories this group uses, in the standard order, settlement last.
    static func usedCategories(_ expenses: [GroupExpense]) -> [ExpenseCategory] {
        let used = Set(expenses.map { $0.category ?? "general" })
        return (ExpenseCategory.all + [.settlement]).filter { used.contains($0.id) }
    }

    /// Mixed-currency debt: "€20.00 EUR + $10.00 USD" (legacy compileFormulaString).
    static func formula(_ breakdown: [Currency: Decimal]) -> String {
        Currency.allCases.compactMap { currency in
            guard let amount = breakdown[currency] else { return nil }
            let minUnit: Decimal = currency.decimals == 0 ? 1 : Decimal(string: "0.01")!
            guard abs(amount) >= minUnit else { return nil }
            return "\(Money.format(amount, currency)) \(currency.code)"
        }
        .joined(separator: " + ")
    }

    /// multiple-payers.md: "Ken", or "Ken +1" with the number of other payers.
    static func payerLabel(_ expense: GroupExpense, mainPayer: String) -> String {
        expense.payers.count > 1 ? "\(mainPayer) +\(expense.payers.count - 1)" : mainPayer
    }

    /// Rule 1: the person who added it, any payer, or the group owner.
    static func canManage(_ expense: GroupExpense, me: UUID?, owner: UUID?) -> Bool {
        guard let me else { return false }
        return expense.createdBy == me || expense.isPayer(me) || owner == me
    }

    /// Rule 1: "Added by <first name>" when someone who didn't pay added it.
    static func addedByText(_ expense: GroupExpense, members: [GroupMember], me: UUID?) -> String? {
        guard let creator = expense.createdBy, !expense.isPayer(creator) else { return nil }
        if creator == me { return String(localized: "Added by you", bundle: .ui) }
        guard let name = members.first(where: { $0.userID == creator })?.firstName else {
            return String(localized: "Added by a former member", bundle: .ui)
        }
        return String(localized: "Added by \(name)", bundle: .ui)
    }
}
