package com.hoshizora.xpenzes.feature.groupdetail

import java.math.BigDecimal
import java.math.RoundingMode
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/**
 * Pure numbers for the Stats sheet (specs/group-summary.md rules 8-20, shared/fixtures/groupStats.json).
 * Amounts are in the home currency, rounded to `scale`. A stat that says nothing is null.
 */
data class GroupStats(
    /** The first and last counted expense's day. */
    val firstDay: LocalDate? = null,
    val lastDay: LocalDate? = null,
    val spentMost: Leader? = null,
    val spentLeast: Leader? = null,
    val paidMost: Leader? = null,
    val perPerson: PerPerson? = null,
    val perDay: PerDay? = null,
    val timeline: Timeline? = null,
    val priciestDay: DayAmount? = null,
    val biggest: TopExpense? = null,
    /** By category id (rule 18). */
    val categoryLeaders: Map<String, Leader> = emptyMap(),
    val mostAdded: Adder? = null,
    val mostTalked: Talked? = null,
) {
    /** Everyone tied for a stat, and the top one's amount. */
    data class Leader(val ids: List<String>, val amount: BigDecimal)
    data class PerPerson(val amount: BigDecimal, val people: Int)
    data class PerDay(val amount: BigDecimal, val days: Int)
    data class DayAmount(val day: LocalDate, val amount: BigDecimal)
    data class TopExpense(val expenseId: Long, val amount: BigDecimal)
    data class Adder(val ids: List<String>, val count: Int)
    data class Talked(val expenseId: Long, val count: Int)

    enum class BarUnit { DAY, MONTH, YEAR }

    /** Bars in order, zero bars included; `day` is the first day of the bar. */
    data class Timeline(val unit: BarUnit, val bars: List<DayAmount>) {
        /** The highest bar, the earliest on a tie. */
        val highest: DayAmount get() = bars.maxBy { it.amount }
    }

    companion object {
        /** Rule 8: whole days, both included, as a start and an end that isn't. */
        fun bounds(from: LocalDate, to: LocalDate, zone: ZoneId): Pair<Instant, Instant> =
            from.atStartOfDay(zone).toInstant() to to.plusDays(1).atStartOfDay(zone).toInstant()

        /**
         * @param members current members, in the group's member order.
         * @param summary [SpendingSummary.compute] of the same expenses, period and conversion.
         */
        fun compute(
            expenses: List<GroupExpense>,
            shares: List<ExpenseShare>,
            members: List<String>,
            summary: SpendingSummary,
            since: Instant?,
            until: Instant?,
            scale: Int,
            zone: ZoneId,
            toHome: (GroupExpense, BigDecimal) -> BigDecimal,
        ): GroupStats {
            val counted = expenses.filter { SpendingSummary.isCounted(it, since, until) }
                .sortedWith(compareBy({ it.createdAt }, { it.id }))
            if (counted.isEmpty()) return GroupStats()
            fun round(v: BigDecimal) = v.setScale(scale, RoundingMode.HALF_UP)

            val byId = counted.associateBy { it.id }
            val paid = counted.flatMap { e -> e.paidAmounts.map { it.userId to toHome(e, it.amount) } }.sums()
            val countedShares = shares.mapNotNull { s -> byId[s.expenseId]?.let { e -> e to s } }
            val owed = countedShares.map { (e, s) -> s.userId to toHome(e, s.amount) }.sums()

            // Rule 10's order: members, then the summary's former members by id.
            val people = members + summary.people.filter { it.isFormer }.map { it.userId }.sortedBy { it.lowercase() }
            // Rule 10: one leftover minor unit per expense.
            fun tolerance(of: List<GroupExpense>) = of.fold(BigDecimal.ZERO) { sum, e -> sum + toHome(e, BigDecimal.ONE.movePointLeft(e.currency.decimals)) }

            fun leader(ids: List<String>, values: Map<String, BigDecimal>, tolerance: BigDecimal, lowest: Boolean = false): Leader? {
                if (ids.size < 2) return null
                fun value(id: String) = values[id] ?: BigDecimal.ZERO
                val top = if (lowest) ids.minOf(::value) else ids.maxOf(::value)
                if (round(top).signum() <= 0) return null
                val tied = ids.filter { (value(it) - top).abs() <= tolerance || round(value(it)) == round(top) }
                return if (tied.size == ids.size) null else Leader(tied, round(top))
            }

            val sharing = members.filter { round(owed[it] ?: BigDecimal.ZERO).signum() > 0 }
            val categoryLeaders = counted.groupBy { it.category ?: "general" }.mapNotNull { (category, inCategory) ->
                val ids = inCategory.map { it.id }.toSet()
                val values = countedShares.filter { (e, _) -> e.id in ids }.map { (e, s) -> s.userId to toHome(e, s.amount) }.sums()
                leader(people, values, tolerance(inCategory))?.let { category to it }
            }.toMap()

            val byDay = counted.map { it.createdAt.atZone(zone).toLocalDate() to toHome(it, it.amount) }.sums()
            val total = byDay.values.fold(BigDecimal.ZERO, BigDecimal::add)
            fun average(n: Int) = total.divide(BigDecimal(n), scale, RoundingMode.HALF_UP)
            val sharers = owed.values.count { round(it).signum() > 0 }
            val first = byDay.keys.min()
            val last = byDay.keys.max()
            val days = ChronoUnit.DAYS.between(first, last).toInt() + 1

            val added = counted.mapNotNull { it.createdBy ?: it.paidBy }.groupingBy { it }.eachCount()
            val adders = people + (added.keys - people.toSet()).sortedBy { it.lowercase() }
            val mostAdded = added.values.maxOrNull()?.let { most -> Adder(adders.filter { added[it] == most }, most) }

            return GroupStats(
                firstDay = first,
                lastDay = last,
                spentMost = leader(people, owed, tolerance(counted)),
                spentLeast = if (sharing.size >= 3) leader(sharing, owed, tolerance(counted), lowest = true) else null,
                paidMost = leader(people, paid, BigDecimal.ZERO),
                perPerson = if (sharers >= 2) PerPerson(average(sharers), sharers) else null,
                perDay = if (days >= 2) PerDay(average(days), days) else null,
                timeline = if (days >= 2) timeline(byDay, first, last, days, ::round) else null,
                // `counted` is sorted, so maxBy (first of equals) is the earliest.
                priciestDay = if (byDay.size >= 2) byDay.map { DayAmount(it.key, round(it.value)) }.sortedBy { it.day }.maxBy { it.amount } else null,
                biggest = if (counted.size >= 2) counted.map { TopExpense(it.id, round(toHome(it, it.amount))) }.maxBy { it.amount } else null,
                categoryLeaders = categoryLeaders,
                mostAdded = mostAdded?.takeIf { adders.size >= 2 && it.ids.size < adders.size },
                mostTalked = counted.maxBy { it.commentCount }.takeIf { it.commentCount > 0 }?.let { Talked(it.id, it.commentCount) },
            )
        }

        /** Rule 15. */
        private fun timeline(byDay: Map<LocalDate, BigDecimal>, first: LocalDate, last: LocalDate, days: Int, round: (BigDecimal) -> BigDecimal): Timeline {
            val months = ChronoUnit.MONTHS.between(first.withDayOfMonth(1), last.withDayOfMonth(1)) + 1
            val unit = if (days <= 31) BarUnit.DAY else if (months <= 24) BarUnit.MONTH else BarUnit.YEAR
            fun barStart(day: LocalDate) = when (unit) {
                BarUnit.DAY -> day
                BarUnit.MONTH -> day.withDayOfMonth(1)
                BarUnit.YEAR -> day.withDayOfYear(1)
            }
            val sums = byDay.map { (day, amount) -> barStart(day) to amount }.sums()
            val bars = generateSequence(barStart(first)) {
                when (unit) {
                    BarUnit.DAY -> it.plusDays(1)
                    BarUnit.MONTH -> it.plusMonths(1)
                    BarUnit.YEAR -> it.plusYears(1)
                }
            }.takeWhile { it <= last }
            return Timeline(unit, bars.map { DayAmount(it, round(sums[it] ?: BigDecimal.ZERO)) }.toList())
        }

        private fun <K> List<Pair<K, BigDecimal>>.sums(): Map<K, BigDecimal> =
            groupingBy { it.first }.fold(BigDecimal.ZERO) { sum, (_, amount) -> sum + amount }
    }
}
