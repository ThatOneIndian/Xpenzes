package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.core.money.Currency
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.math.BigDecimal

/** specs/localization.md rule 12 and "Client calls": the settlement and reminder writes. */
class SettleNotificationTest {
    @Test fun settlementRowCarriesKindAndExpenseIdAsNumber() {
        val row = SettleApi.settlementNotification("recipient", "me", "g1", 4242L, "msg")
        assertEquals(
            Json.parseToJsonElement("""{"user_id":"recipient","sender_id":"me","type":"settlement","kind":"settlement","params":{"expense_id":4242},"message":"msg","group_id":"g1"}"""),
            row,
        )
        // expense_id is a JSON number, not a string.
        assertEquals("""{"expense_id":4242}""", row["params"].toString())
    }

    @Test fun settlementRowWithoutIdIsTheLegacyShape() {
        val row = SettleApi.settlementNotification("recipient", "me", "g1", null, "msg")
        assertEquals(
            Json.parseToJsonElement("""{"user_id":"recipient","sender_id":"me","type":"settlement","message":"msg","group_id":"g1"}"""),
            row,
        )
        assertNull(row["kind"]); assertNull(row["params"])
    }

    @Test fun reminderRowCarriesAmountStringAndCurrency() {
        val usd = SettleApi.reminderNotification("debtor", "me", "g1", BigDecimal("30"), Currency.USD, "msg")
        assertEquals(
            Json.parseToJsonElement("""{"user_id":"debtor","sender_id":"me","type":"reminder","kind":"reminder","params":{"amount":"30.00","currency":"USD"},"message":"msg","group_id":"g1"}"""),
            usd,
        )
        val jpy = SettleApi.reminderNotification("debtor", "me", "g1", BigDecimal("1200"), Currency.JPY, "m")
        assertEquals("""{"amount":"1200","currency":"JPY"}""", jpy["params"].toString())
        val twd = SettleApi.reminderNotification("debtor", "me", "g1", BigDecimal("349.6"), Currency.TWD, "m")
        assertEquals("""{"amount":"350","currency":"TWD"}""", twd["params"].toString())
        val eur = SettleApi.reminderNotification("debtor", "me", "g1", BigDecimal("3.005"), Currency.EUR, "m")
        assertEquals("""{"amount":"3.01","currency":"EUR"}""", eur["params"].toString())
        val gbp = SettleApi.reminderNotification("debtor", "me", "g1", BigDecimal("0.5"), Currency.GBP, "m")
        assertEquals("""{"amount":"0.50","currency":"GBP"}""", gbp["params"].toString())
    }

    @Test fun englishMessages() {
        assertEquals("Alex Kim posted a settlement payment of 30.00 USD with you in Tokyo trip.",
            SettleLogic.settlementMessage("Alex Kim", BigDecimal("30"), Currency.USD, "Tokyo trip", false))
        assertEquals("Alex Kim posted a settlement payment of 1200 JPY with you.",
            SettleLogic.settlementMessage("Alex Kim", BigDecimal("1200"), Currency.JPY, "Direct", true))
        assertEquals("Alex Kim sent a friendly reminder: you owe 30.00 USD in Tokyo trip.",
            SettleLogic.reminderMessage("Alex Kim", BigDecimal("30"), Currency.USD, "Tokyo trip", false))
        assertEquals("Alex Kim sent a friendly reminder: you owe 350 TWD.",
            SettleLogic.reminderMessage("Alex Kim", BigDecimal("350"), Currency.TWD, "Direct", true))
    }

    @Test fun nullOrBlankNameIsSomeone() {
        assertEquals("Someone posted a settlement payment of 1.00 EUR with you in G.", SettleLogic.settlementMessage(null, BigDecimal.ONE, Currency.EUR, "G", false))
        assertEquals("Someone posted a settlement payment of 1.00 EUR with you.", SettleLogic.settlementMessage("  ", BigDecimal.ONE, Currency.EUR, "G", true))
        assertEquals("Someone sent a friendly reminder: you owe 1.00 GBP in G.", SettleLogic.reminderMessage(null, BigDecimal.ONE, Currency.GBP, "G", false))
        assertEquals("Someone sent a friendly reminder: you owe 1.00 GBP.", SettleLogic.reminderMessage("", BigDecimal.ONE, Currency.GBP, "G", true))
    }

    @Test fun messagesAreCappedAt500Characters() {
        val long = "g".repeat(2000)
        val s = SettleLogic.settlementMessage("A", BigDecimal.ONE, Currency.USD, long, false)
        val r = SettleLogic.reminderMessage("A", BigDecimal.ONE, Currency.USD, long, false)
        assertEquals(500, s.length)
        assertEquals(500, r.length)
        assertEquals(true, s.startsWith("A posted a settlement payment of 1.00 USD with you in g"))
        // Short ones are untouched.
        assertEquals(true, SettleLogic.settlementMessage("A", BigDecimal.ONE, Currency.USD, "G", false).length < 500)
    }

    @Test fun expenseIdFromTheRpcResult() {
        fun id(json: String) = SettleLogic.expenseId(Json.parseToJsonElement(json))
        assertEquals(98765432101L, id("""{"id":98765432101,"group_id":"g","paid_by":"u","description":"x","amount":30.00,"currency":"USD","category":"settlement"}"""))
        assertEquals(12L, id("""[{"id":12}]"""))
        assertNull(id("""{"id":"12"}"""))
        assertNull(id("""{"id":null}"""))
        assertNull(id("""{"id":1.5}"""))
        assertNull(id("""{"id":{"a":1}}"""))
        assertNull(id("""{"expense":{"id":1}}"""))
        assertNull(id("{}"))
        assertNull(id("[]"))
        assertNull(id("null"))
        assertNull(id("12"))
        assertNull(id("\"x\""))
        assertNull(SettleLogic.expenseId(null))
    }
}
