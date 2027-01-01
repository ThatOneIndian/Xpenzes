package com.hoshizora.xpenzes.feature.groupdetail

import java.math.BigDecimal
import java.math.RoundingMode
import java.time.ZoneId

/** Two groups side by side, all time, in the home currency (specs/group-summary.md rules 27-30). */
data class GroupComparison(val left: Side, val right: Side) {
    data class Side(
        val total: BigDecimal,
        val count: Int,
        val perPerson: BigDecimal?,
        val perDay: BigDecimal?,
        val biggest: BigDecimal?,
        val categories: Map<String, BigDecimal>,
    )

    /** The bars are a whole percent of the biggest amount in any row. */
    data class Category(val id: String, val left: BigDecimal, val right: BigDecimal, val leftBar: Int, val rightBar: Int)

    val categories: List<Category> = run {
        val top = (left.categories.values + right.categories.values).maxOrNull() ?: BigDecimal.ZERO
        fun bar(amount: BigDecimal) =
            if (top.signum() <= 0) 0 else amount.multiply(BigDecimal(100)).divide(top, 0, RoundingMode.HALF_UP).toInt()
        (left.categories.keys + right.categories.keys).map { id ->
            val l = left.categories[id] ?: BigDecimal.ZERO
            val r = right.categories[id] ?: BigDecimal.ZERO
            Category(id, l, r, bar(l), bar(r))
        }.sortedWith(compareByDescending<Category> { it.left + it.right }.thenBy { it.id })
    }

    companion object {
        fun side(data: GroupDetailData, scale: Int, zone: ZoneId, toHome: (GroupExpense, BigDecimal) -> BigDecimal): Side {
            val members = data.members.map { it.userId }
            val summary = SpendingSummary.compute(data.expenses, data.shares, members, null, scale, null, toHome)
            val stats = GroupStats.compute(data.expenses, data.shares, members, summary, null, null, scale, zone, toHome)
            return Side(summary.total, summary.count, stats.perPerson?.amount, stats.perDay?.amount, stats.biggest?.amount,
                summary.categories.associate { it.id to it.amount })
        }
    }
}
