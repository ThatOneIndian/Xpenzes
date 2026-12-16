package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.balances.PairDebt
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant
import java.time.LocalDate

/** shared/fixtures/leaveGroup.json */
class LeaveGroupFixtureTest {
    @Test fun allCases() {
        val cases = Fixtures.load("leaveGroup.json").getValue("cases").jsonArray.map { it.jsonObject }
        assertTrue(cases.size >= 10)
        cases.forEach { c ->
            val name = c.getValue("name").jsonPrimitive.content
            val owner = c["owner"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
            val members = c.getValue("members").jsonArray.map {
                it.jsonObject.let { m -> LeaveGroupLogic.Member(m.getValue("id").jsonPrimitive.content, m.getValue("name").jsonPrimitive.content) }
            }
            val debts = c.getValue("debts").jsonArray.map {
                it.jsonObject.let { d -> LeaveGroupLogic.Debt(d.getValue("debtor").jsonPrimitive.content, d.getValue("creditor").jsonPrimitive.content) }
            }
            val pending = c.getValue("pendingExpenses").jsonArray.map {
                it.jsonObject.let { p ->
                    LeaveGroupLogic.Pending(p["paidBy"]?.takeIf { v -> v != JsonNull }?.jsonPrimitive?.content,
                        p.getValue("shares").jsonObject.mapValues { (_, v) -> BigDecimal(v.jsonPrimitive.long) })
                }
            }
            val expected = c.getValue("expected").jsonObject
            val result = expected.getValue("result").jsonPrimitive.content
            val newOwner = expected["newOwner"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
            when (val check = LeaveGroupLogic.check(c.getValue("me").jsonPrimitive.content, owner, members, debts, pending)) {
                is LeaveGroupLogic.Check.Allowed -> {
                    assertEquals(name, "ok", result)
                    assertEquals(name, newOwner, check.newOwner)
                }
                is LeaveGroupLogic.Check.Blocked -> {
                    assertEquals(name, result, check.blocker.raw)
                    assertNull(name, newOwner)
                }
            }
        }
    }
}

/** specs/leave-group.md rules 3-6. */
class LeaveGroupTest {
    private val date = Instant.parse("2026-12-15T03:00:00Z")

    private fun data(debts: List<PairDebt> = emptyList(), pending: Boolean = false) = GroupDetailData(
        info = GroupInfo("g", "Tokyo trip", null, "a", false, "abc"),
        members = listOf(GroupMember(1, "a", "Alex Kim"), GroupMember(2, "b", "Bo Lee")),
        expenses = listOf(GroupExpense(7, "a", "Taxi", BigDecimal(5000), Currency.JPY, "transport", null, date, null, "a",
            isPending = pending, quotedAmount = if (pending) BigDecimal(5000) else null)),
        shares = listOf(ExpenseShare(7, "a", BigDecimal(2500)), ExpenseShare(7, "b", BigDecimal(2500))),
        debts = debts,
    )

    @Test fun checkFromLoadedData() {
        val debt = PairDebt("g", "b", "a", Currency.JPY, BigDecimal(2500), BigDecimal(16), mapOf(Currency.JPY to BigDecimal(2500)))
        assertEquals(LeaveGroupLogic.Check.Blocked(LeaveGroupLogic.Blocker.BalanceNotZero), LeaveGroupLogic.check("b", data(debts = listOf(debt))))
        assertEquals(LeaveGroupLogic.Check.Blocked(LeaveGroupLogic.Blocker.PendingExpense), LeaveGroupLogic.check("b", data(pending = true)))
        assertEquals(LeaveGroupLogic.Check.Allowed(null), LeaveGroupLogic.check("b", data()))
        assertEquals(LeaveGroupLogic.Check.Allowed("b"), LeaveGroupLogic.check("a", data()))
    }

    @Test fun confirmLines() {
        assertEquals(listOf("You'll no longer see this group's expenses or chat. Your past expenses stay in the group."),
            LeaveGroupLogic.confirmLines(null, false))
        val all = LeaveGroupLogic.confirmLines("Bo Lee", true)
        assertEquals("Bo Lee becomes the owner.", all[1])
        assertEquals("Repeating expenses you're part of will stop.", all[2])
    }

    @Test fun blockerMessages() {
        assertEquals("You're the last member. Delete the group instead.", LeaveGroupLogic.Blocker.LastMember.message)
    }

    @Test fun serverOutcomes() {
        assertEquals(LeaveGroupLogic.Outcome.Left, LeaveGroupLogic.Outcome.of("left"))
        assertEquals(LeaveGroupLogic.Outcome.Blocked(LeaveGroupLogic.Blocker.BalanceNotZero), LeaveGroupLogic.Outcome.of("balance_not_zero"))
        assertEquals(LeaveGroupLogic.Outcome.Blocked(LeaveGroupLogic.Blocker.PendingExpense), LeaveGroupLogic.Outcome.of("pending_expense"))
        assertEquals(LeaveGroupLogic.Outcome.Blocked(LeaveGroupLogic.Blocker.LastMember), LeaveGroupLogic.Outcome.of("last_member"))
        assertEquals(LeaveGroupLogic.Outcome.NotAllowed, LeaveGroupLogic.Outcome.of("direct_group"))
        assertEquals(LeaveGroupLogic.Outcome.NotAllowed, LeaveGroupLogic.Outcome.of("not_member"))
    }

    @Test fun recurringInvolvement() {
        val r = RecurringExpense(1, "Cleaning", BigDecimal(20), Currency.USD, "weekly", LocalDate.of(2026, 12, 22), "a", setOf("b"))
        assertTrue(r.involves("a") && r.involves("b"))
        assertFalse(r.involves("c") || r.involves(null))
    }

    @Test fun formerMembers() {
        var d = data()
        d = d.copy(
            shares = d.shares + ExpenseShare(7, "c", BigDecimal.ZERO),
            expenses = d.expenses + GroupExpense(8, "c", "Lunch", BigDecimal.TEN, Currency.USD, null, null, date, createdBy = "c"),
        )
        assertEquals(listOf("c"), GroupDetailLogic.formerMemberIds(d))
        d = d.copy(formerMembers = listOf(GroupMember(0, "c", "Cy Park")))
        assertEquals(listOf("a", "b", "c"), d.people.map { it.userId })
    }
}
