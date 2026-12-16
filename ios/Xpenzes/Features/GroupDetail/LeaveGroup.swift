import Foundation
import Supabase

/// specs/leave-group.md rules 2-5 (shared/fixtures/leaveGroup.json).
enum LeaveGroupLogic {
    /// Why leaving isn't allowed; raw values are what `leave_group` returns.
    enum Blocker: String, Equatable, Sendable {
        case balanceNotZero = "balance_not_zero"
        case pendingExpense = "pending_expense"
        case lastMember = "last_member"

        var message: String {
            switch self {
            case .balanceNotZero:
                String(localized: "You can leave once your balance in this group is zero. Settle up with everyone first.", bundle: .ui)
            case .pendingExpense:
                String(localized: "You're part of a pending expense in this group. Finalize or delete it first.", bundle: .ui)
            case .lastMember:
                String(localized: "You're the last member. Delete the group instead.", bundle: .ui)
            }
        }
    }

    enum Check<ID: Hashable>: Equatable {
        /// `newOwner` is set when I'm the owner (rule 3.2).
        case allowed(newOwner: ID?)
        case blocked(Blocker)
    }

    struct Member<ID: Hashable> {
        let id: ID
        let fullName: String
    }

    struct Pending<ID: Hashable> {
        let paidBy: ID?
        let shares: [ID: Decimal]
    }

    /// Profiles of deleted accounts are renamed to this (delete_my_account).
    static let deletedName = "Deleted user"

    /// Rule 2 in order, then rule 3.2's new owner. `members` are the accepted members, oldest first.
    static func check<ID: Hashable>(me: ID, owner: ID?, members: [Member<ID>], debts: [(debtor: ID, creditor: ID)],
                                    pending: [Pending<ID>]) -> Check<ID> {
        if debts.contains(where: { $0.debtor == me || $0.creditor == me }) { return .blocked(.balanceNotZero) }
        if pending.contains(where: { $0.paidBy == me || ($0.shares[me] ?? 0) > 0 }) { return .blocked(.pendingExpense) }
        guard let next = members.first(where: { $0.id != me && $0.fullName != deletedName }) else {
            return .blocked(.lastMember)
        }
        return .allowed(newOwner: owner == me ? next.id : nil)
    }

    /// From what group detail loaded.
    static func check(me: UUID, data: GroupDetailData) -> Check<UUID> {
        let pending = data.expenses.filter(\.isPending).map { e in
            Pending<UUID>(paidBy: e.paidBy, shares: Dictionary(
                data.shares.filter { $0.expenseID == e.id }.map { ($0.userID, $0.amount) }, uniquingKeysWith: +))
        }
        return check(me: me, owner: data.info.createdBy,
                     members: data.members.map { Member<UUID>(id: $0.userID, fullName: $0.fullName) },
                     debts: data.debts.map { (debtor: $0.debtorID, creditor: $0.creditorID) },
                     pending: pending)
    }

    /// Rule 4: the confirmation's message.
    static func confirmMessage(newOwnerName: String?, stopsRepeating: Bool) -> String {
        var lines = [String(localized: "You'll no longer see this group's expenses or chat. Your past expenses stay in the group.", bundle: .ui)]
        if let newOwnerName { lines.append(String(localized: "\(newOwnerName) becomes the owner.", bundle: .ui)) }
        if stopsRepeating { lines.append(String(localized: "Repeating expenses you're part of will stop.", bundle: .ui)) }
        return lines.joined(separator: "\n\n")
    }

    /// Rule 5: what the server said.
    enum Outcome: Equatable {
        case left
        case blocked(Blocker)
        case notAllowed

        init(_ raw: String) {
            if raw == "left" { self = .left }
            else if let blocker = Blocker(rawValue: raw) { self = .blocked(blocker) }
            else { self = .notAllowed }
        }
    }
}

enum LeaveGroupAPI {
    static func leave(groupID: UUID) async throws -> LeaveGroupLogic.Outcome {
        let raw: String = try await Backend.client.rpc("leave_group", params: ["p_group_id": groupID]).execute().value
        return LeaveGroupLogic.Outcome(raw)
    }
}
