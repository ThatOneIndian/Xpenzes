package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.money.Currency
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneOffset

/** specs/group-summary.md rules 21-24. */
class StatsRecapTest {
    private fun recap(direct: Boolean = false, names: Boolean = true, amounts: Boolean = true): StatsRecap {
        val people = listOf("a" to "Alex Kim", "b" to "Blair Ito", "c" to "Casey Wu").take(if (direct) 2 else 3)
        val data = GroupDetailData(
            info = GroupInfo("g", "Tokyo trip", null, "a", direct, null),
            members = people.mapIndexed { i, (id, name) -> GroupMember(i.toLong(), id, name) },
            expenses = listOf(
                GroupExpense(1, "a", "Dinner", BigDecimal("90.00"), Currency.USD, "food", null, Instant.parse("2026-12-01T12:00:00Z"), createdBy = "a"),
                GroupExpense(2, "a", "Taxi", BigDecimal("10.00"), Currency.USD, "transport", null, Instant.parse("2026-12-04T12:00:00Z"), createdBy = "a"),
            ),
            shares = listOf(ExpenseShare(1, "a", BigDecimal("30.00")), ExpenseShare(1, "b", BigDecimal("60.00")), ExpenseShare(2, "b", BigDecimal("10.00"))),
        )
        val members = data.members.map { it.userId }
        val toHome = { _: GroupExpense, amount: BigDecimal -> amount }
        val summary = SpendingSummary.compute(data.expenses, data.shares, members, null, 2, null, toHome)
        val stats = GroupStats.compute(data.expenses, data.shares, members, summary, null, null, 2, ZoneOffset.UTC, toHome)
        return StatsRecap.of(data, summary, stats, Currency.USD, names, amounts)
    }

    @Test fun namesPeopleByFirstNameAndShowsEveryAmount() {
        val r = recap()
        assertEquals("Tokyo trip", r.title)
        assertEquals("Dec 1, 2026 – Dec 4, 2026", r.dates)
        assertEquals("$100.00", r.total)
        assertEquals("2 expenses", r.count)
        assertEquals("$50.00 per person", r.perPerson)
        assertEquals(listOf(
            StatsRecap.Row(R.string.spent_the_most, "Blair", "$70.00"),
            StatsRecap.Row(R.string.paid_the_most, "Alex", "$100.00"),
            StatsRecap.Row(R.string.biggest_expense, "Dinner", "$90.00"),
            StatsRecap.Row(R.string.priciest_day, "Dec 1, 2026", "$90.00"),
            StatsRecap.Row(R.string.most_expenses_added, "Alex", "2 expenses"),
        ), r.rows)
        assertEquals(listOf(StatsRecap.Category("food", 90, "$90.00"), StatsRecap.Category("transport", 10, "$10.00")), r.categories)
    }

    @Test fun withoutNamesNoRowNamesAPerson() {
        val r = recap(names = false)
        assertEquals(listOf(R.string.biggest_expense, R.string.priciest_day), r.rows.map { it.label })
        assertFalse("Alex" in r.toString() || "Blair" in r.toString())
    }

    @Test fun withoutAmountsNoMoneyIsLeftAnywhere() {
        val r = recap(amounts = false)
        assertNull(r.total)
        assertNull(r.perPerson)
        assertEquals(listOf(90, 10), r.categories.map { it.percent })
        assertTrue("$" !in r.toString())
    }

    @Test fun aFriendGroupIsTitledByFirstNamesOrStatsWithoutNames() {
        assertEquals("Alex & Blair", recap(direct = true).title)
        assertEquals("Stats", recap(direct = true, names = false).title)
    }
}
