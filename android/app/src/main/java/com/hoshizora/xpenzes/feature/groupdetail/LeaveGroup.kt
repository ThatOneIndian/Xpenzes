package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import java.math.BigDecimal

/** specs/leave-group.md rules 2-5 (shared/fixtures/leaveGroup.json). */
object LeaveGroupLogic {
    /** Why leaving isn't allowed; [raw] is what `leave_group` returns. */
    enum class Blocker(val raw: String) {
        BalanceNotZero("balance_not_zero"),
        PendingExpense("pending_expense"),
        LastMember("last_member");

        val message: String
            get() = when (this) {
                BalanceNotZero -> str(R.string.you_can_leave_once_your_balance_in_this_group_is_zero_settle)
                PendingExpense -> str(R.string.youre_part_of_a_pending_expense_in_this_group_finalize_or_de)
                LastMember -> str(R.string.youre_the_last_member_delete_the_group_instead)
            }

        companion object {
            fun of(raw: String): Blocker? = entries.firstOrNull { it.raw == raw }
        }
    }

    sealed interface Check {
        /** [newOwner] is set when I'm the owner (rule 3.2). */
        data class Allowed(val newOwner: String?) : Check
        data class Blocked(val blocker: Blocker) : Check
    }

    data class Member(val id: String, val fullName: String)
    data class Debt(val debtor: String, val creditor: String)
    data class Pending(val paidBy: String?, val shares: Map<String, BigDecimal>)

    /** Profiles of deleted accounts are renamed to this (delete_my_account). */
    const val DELETED_NAME = "Deleted user"

    /** Rule 2 in order, then rule 3.2's new owner. [members] are the accepted members, oldest first. */
    fun check(me: String, owner: String?, members: List<Member>, debts: List<Debt>, pending: List<Pending>): Check {
        if (debts.any { it.debtor == me || it.creditor == me }) return Check.Blocked(Blocker.BalanceNotZero)
        if (pending.any { it.paidBy == me || (it.shares[me] ?: BigDecimal.ZERO).signum() > 0 }) {
            return Check.Blocked(Blocker.PendingExpense)
        }
        val next = members.firstOrNull { it.id != me && it.fullName != DELETED_NAME }
            ?: return Check.Blocked(Blocker.LastMember)
        return Check.Allowed(if (owner == me) next.id else null)
    }

    /** From what group detail loaded. */
    fun check(me: String, data: GroupDetailData): Check = check(
        me = me,
        owner = data.info.createdBy,
        members = data.members.map { Member(it.userId, it.fullName) },
        debts = data.debts.map { Debt(it.debtorId, it.creditorId) },
        pending = data.expenses.filter { it.isPending }.map { e ->
            Pending(e.paidBy, data.shares.filter { it.expenseId == e.id }
                .groupBy { it.userId }.mapValues { (_, s) -> s.fold(BigDecimal.ZERO) { acc, x -> acc + x.amount } })
        },
    )

    /** Rule 4: the confirmation's lines. */
    fun confirmLines(newOwnerName: String?, stopsRepeating: Boolean): List<String> = buildList {
        add(str(R.string.youll_no_longer_see_this_groups_expenses_or_chat_your_past_e))
        if (newOwnerName != null) add(str(R.string.n_becomes_the_owner, newOwnerName))
        if (stopsRepeating) add(str(R.string.repeating_expenses_youre_part_of_will_stop))
    }

    /** Rule 5: what the server said. */
    sealed interface Outcome {
        data object Left : Outcome
        data class Blocked(val blocker: Blocker) : Outcome
        data object NotAllowed : Outcome

        companion object {
            fun of(raw: String): Outcome = when (raw) {
                "left" -> Left
                else -> Blocker.of(raw)?.let { Blocked(it) } ?: NotAllowed
            }
        }
    }
}
