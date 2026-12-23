package com.hoshizora.xpenzes.feature.activity

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** specs/activity-log.md rules 4-6 and the PostgREST shape. English comes from values/strings.xml. */
class ActivityLogicTest {
    private val ana = ActivityPerson("Ana Lopez")
    private val ben = ActivityPerson("Ben Ito")

    private fun entry(
        action: String, desc: String? = "Dinner", amount: String = "60.00", currency: String = "USD",
        settlement: Boolean = false, pending: Boolean = false, recurring: Boolean = false,
        old: String? = null, oldCurrency: String? = null, oldDesc: String? = null, changes: List<String> = emptyList(),
        actorId: String? = "a", actor: ActivityPerson? = ana,
    ) = ActivityEntry(
        id = 1, action = action, expenseId = 7, isSettlement = settlement, isPending = pending, isRecurring = recurring,
        description = desc, amount = amount, currency = currency, oldAmount = old, oldCurrency = oldCurrency,
        oldDescription = oldDesc, changes = changes, actorId = actorId, payerId = "a",
        recipientId = if (settlement) "b" else null, actor = actor, payer = ana, recipient = if (settlement) ben else null,
    )

    @Test fun expenseSentences() {
        assertEquals("Ana added \"Dinner\" (\$60.00)", ActivityLogic.sentence(entry("added")))
        assertEquals("Ana added \"Dinner\" (pending, about ¥12000)",
            ActivityLogic.sentence(entry("added", amount = "12000", currency = "JPY", pending = true)))
        assertEquals("Repeating expense \"Dinner\" was added (\$30.00)",
            ActivityLogic.sentence(entry("added", amount = "30", recurring = true, actorId = null, actor = null)))
        assertEquals("Ana edited \"Team dinner\"", ActivityLogic.sentence(entry("edited", desc = "Team dinner")))
        assertEquals("Ana deleted \"Dinner\" (\$80.00)", ActivityLogic.sentence(entry("deleted", amount = "80")))
    }

    @Test fun finalizedShowsTheQuoteOnlyWhenDifferent() {
        assertEquals("Ana finalized \"Car rental\" at ¥13201 (quoted ¥12000)",
            ActivityLogic.sentence(entry("finalized", desc = "Car rental", amount = "13201", currency = "JPY", old = "12000", oldCurrency = "JPY")))
        assertEquals("Ana finalized \"Car rental\" at ¥12000",
            ActivityLogic.sentence(entry("finalized", desc = "Car rental", amount = "12000", currency = "JPY", old = "12000.0", oldCurrency = "JPY")))
        assertEquals("Ana finalized \"Car rental\" at ¥12000",
            ActivityLogic.sentence(entry("finalized", desc = "Car rental", amount = "12000", currency = "JPY")))
    }

    @Test fun settlementSentences() {
        assertEquals("Ana paid Ben \$40.00", ActivityLogic.sentence(entry("added", amount = "40", settlement = true)))
        assertEquals("Ben recorded that Ana paid Ben \$40.00",
            ActivityLogic.sentence(entry("added", amount = "40", settlement = true, actorId = "b", actor = ben)))
        assertEquals("Ben edited a payment: Ana paid Ben \$40.00",
            ActivityLogic.sentence(entry("edited", amount = "40", settlement = true, actorId = "b", actor = ben)))
        assertEquals("Ana deleted a payment: Ana paid Ben \$40.00",
            ActivityLogic.sentence(entry("deleted", amount = "40", settlement = true)))
    }

    @Test fun names() {
        assertEquals("Ana", ActivityLogic.name(ActivityPerson("  Ana  Lopez "), "a"))
        assertEquals("Deleted user", ActivityLogic.name(ActivityPerson("Deleted user"), "a"))
        assertEquals("Deleted user", ActivityLogic.name(null, "a"))
        assertEquals("Unknown member", ActivityLogic.name(ActivityPerson("  "), "a"))
        assertEquals("Unknown member", ActivityLogic.name(ActivityPerson(null), "a"))
        assertEquals("Someone", ActivityLogic.name(null, null))
    }

    @Test fun unsupportedCurrencyShowsTheCode() {
        assertEquals("12.5 CHF", ActivityLogic.money("12.5", "CHF"))
        assertEquals("\$12.50", ActivityLogic.money("12.5", "usd"))
        assertNull(ActivityLogic.money(null, "USD"))
        assertEquals("Ana added \"Dinner\" (9 CHF)", ActivityLogic.sentence(entry("added", amount = "9", currency = "CHF")))
    }

    @Test fun editDetailsInOrder() {
        val e = entry("edited", desc = "Team dinner", amount = "80", old = "60", oldCurrency = "USD", oldDesc = "Dinner",
            changes = listOf("receipt", "split", "description", "amount", "payer", "category", "note"))
        assertEquals(listOf("Amount: \$60.00 → \$80.00", "Renamed from \"Dinner\"", "Payer changed", "Split changed",
            "Category changed", "Receipt changed", "Note changed"), ActivityLogic.details(e))
        assertEquals(listOf("Amount: \$10.00 → €10.00"),
            ActivityLogic.details(entry("edited", amount = "10", currency = "EUR", old = "10", oldCurrency = "USD", changes = listOf("amount"))))
        assertEquals(listOf("Split changed"), ActivityLogic.details(entry("edited", changes = listOf("split"))))
        assertTrue(ActivityLogic.details(entry("added", changes = listOf("split"))).isEmpty())
    }

    @Test fun icons() {
        assertEquals(ActivityLogic.Icon.Added, ActivityLogic.icon(entry("added")))
        assertEquals(ActivityLogic.Icon.Edited, ActivityLogic.icon(entry("edited")))
        assertEquals(ActivityLogic.Icon.Deleted, ActivityLogic.icon(entry("deleted")))
        assertEquals(ActivityLogic.Icon.Finalized, ActivityLogic.icon(entry("finalized")))
        assertEquals(ActivityLogic.Icon.Settlement, ActivityLogic.icon(entry("deleted", settlement = true)))
    }

    @Test fun mergeSkipsDuplicates() {
        val rows = { ids: IntRange -> ids.reversed().map { entry("added").copy(id = it.toLong()) } }
        assertEquals(listOf(6L, 5L, 4L), ActivityLogic.merge(rows(5..6), rows(4..5)).map { it.id })
    }

    @Test fun decodesRows() {
        val json = Json { ignoreUnknownKeys = true }
        val rows = json.decodeFromString<List<ActivityRow>>(
            """[{"id":12,"action":"edited","expense_id":7,"is_settlement":false,"is_pending":false,"is_recurring":false,
                 "description":"Team dinner","amount":"80.00","currency":"USD","old_amount":"60","old_currency":"USD",
                 "old_description":"Dinner","changes":["amount","description"],"created_at":"2026-12-15T10:00:00.123456+00:00",
                 "actor_id":"a","payer_id":"a","recipient_id":null,"actor":{"full_name":"Ana Lopez"},"payer":{"full_name":"Ana Lopez"},"recipient":null},
                {"id":3,"action":"added","expense_id":null,"is_settlement":false,"is_pending":false,"is_recurring":true,
                 "description":"Internet","amount":"30","currency":"USD","old_amount":null,"old_currency":null,"old_description":null,
                 "changes":[],"created_at":"2026-12-01T00:00:00+00:00","actor_id":null,"payer_id":null,"recipient_id":null,
                 "actor":null,"payer":null,"recipient":null}]""").map { it.toEntry() }
        assertEquals(2, rows.size)
        assertEquals(java.time.Instant.parse("2026-12-15T10:00:00.123456Z"), rows[0].createdAt)
        assertEquals(listOf("Amount: \$60.00 → \$80.00", "Renamed from \"Dinner\""), ActivityLogic.details(rows[0]))
        assertEquals("Repeating expense \"Internet\" was added (\$30.00)", ActivityLogic.sentence(rows[1]))
        assertNull(rows[1].expenseId)
    }
}
