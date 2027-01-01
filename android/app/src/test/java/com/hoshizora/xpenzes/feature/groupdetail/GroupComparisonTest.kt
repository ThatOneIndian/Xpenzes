package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.core.money.Currency
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneOffset
import java.time.temporal.ChronoUnit

/** specs/group-summary.md rules 27-30. */
class GroupComparisonTest {
    private data class Spend(val amount: String, val category: String, val day: Long = 0)

    /** Each expense is split evenly between A and B; its day counts from the first. */
    private fun side(vararg spends: Spend): GroupComparison.Side {
        val start = Instant.parse("2026-12-01T12:00:00Z")
        val data = GroupDetailData(
            info = GroupInfo("g", "G", null, "a", false, null),
            members = listOf(GroupMember(1, "a", "A"), GroupMember(2, "b", "B")),
            expenses = spends.mapIndexed { i, s ->
                GroupExpense(i.toLong(), "a", "x", BigDecimal(s.amount), Currency.USD, s.category, null, start.plus(s.day, ChronoUnit.DAYS))
            },
            shares = spends.flatMapIndexed { i, s -> listOf("a", "b").map { ExpenseShare(i.toLong(), it, BigDecimal(s.amount).divide(BigDecimal(2))) } },
        )
        return GroupComparison.side(data, 2, ZoneOffset.UTC) { _, amount -> amount }
    }

    private fun money(value: String) = BigDecimal(value).setScale(2)

    @Test fun bothSidesAndTheCategoriesOfEither() {
        val both = GroupComparison(
            side(Spend("90.00", "food"), Spend("10.00", "transport", day = 4)),
            side(Spend("20.00", "food"), Spend("30.00", "travel")),
        )
        assertEquals(GroupComparison.Side(money("100"), 2, money("50"), money("20"), money("90"),
            mapOf("food" to money("90"), "transport" to money("10"))), both.left)
        assertEquals(GroupComparison.Side(money("50"), 2, money("25"), null, money("30"),
            mapOf("food" to money("20"), "travel" to money("30"))), both.right)
        assertEquals(listOf("food", "travel", "transport"), both.categories.map { it.id })
        assertEquals(listOf(100 to 22, 0 to 33, 11 to 0), both.categories.map { it.leftBar to it.rightBar })
        assertEquals(0, both.categories[1].left.signum())
    }

    @Test fun aGroupWithoutExpensesIsZeroNotMissing() {
        val both = GroupComparison(side(Spend("5.00", "travel"), Spend("5.00", "food")), side())
        assertEquals(0, both.right.total.signum())
        assertEquals(0, both.right.count)
        assertNull(both.right.perPerson)
        assertNull(both.right.biggest)
        assertEquals(listOf("food", "travel"), both.categories.map { it.id }) // a tie goes by id
        assertTrue(GroupComparison(side(), side()).categories.isEmpty())
    }
}
