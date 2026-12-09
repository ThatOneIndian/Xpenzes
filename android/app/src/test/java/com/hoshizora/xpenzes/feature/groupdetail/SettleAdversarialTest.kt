package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.core.money.Currency
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.nio.charset.StandardCharsets

/** Hostile inputs for the settlement and reminder writes (specs/localization.md rule 12, "Client calls"). */
class SettleAdversarialTest {
    private fun id(json: String) = SettleLogic.expenseId(Json.parseToJsonElement(json))

    @Test fun expenseIdDecodingOddShapes() {
        assertEquals(5L, id("""{"id":5,"extra":{"id":9}}"""))
        assertEquals(0L, id("""{"id":0}"""))
        assertEquals(Long.MAX_VALUE, id("""{"id":9223372036854775807}"""))
        assertNull("beyond Long", id("""{"id":9223372036854775808}"""))
        assertEquals("exponent form of a whole number", 1000L, id("""{"id":1e3}"""))
        assertNull("string id is not a JSON number", id("""{"id":"42"}"""))
        assertNull(id("""{"id":true}"""))
        assertNull(id("""{"id":[1]}"""))
        assertNull("array of arrays", id("""[[{"id":1}]]"""))
        assertNull("first element is null", id("""[null,{"id":1}]"""))
        assertEquals("first row wins", 3L, id("""[{"id":3},{"id":4}]"""))
        assertNull("scalar rows", id("""[1,2]"""))
        assertNull(id("""{"ID":1}"""))
    }

    @Test fun reminderAmountAlwaysMatchesTheServerPattern() {
        val server = Regex("^[0-9]{1,12}(\\.[0-9]{1,4})?$")
        for ((v, c) in listOf("30" to Currency.USD, "0.5" to Currency.GBP, "1E+2" to Currency.EUR, "123456789012" to Currency.JPY,
            "0.005" to Currency.USD, "1200.4" to Currency.JPY, "99.995" to Currency.TWD)) {
            val amount = SettleApi.reminderNotification("d", "m", "g", BigDecimal(v), c, "x")["params"].toString()
            val text = Json.parseToJsonElement(amount).let { (it as JsonObject)["amount"].toString().trim('"') }
            assertTrue("$v $c -> $text", server.matches(text))
            assertTrue("no exponent", !text.contains('E') && !text.contains('e'))
        }
    }

    @Test fun messageCapNeverSplitsASurrogatePair() {
        val prefix = "A posted a settlement payment of 1.00 USD with you in "
        // Put the emoji so that its two UTF-16 units straddle index 500.
        val group = "g".repeat(500 - prefix.length - 1) + "😀" + "tail"
        val m = SettleLogic.settlementMessage("A", BigDecimal.ONE, Currency.USD, group, false)
        assertEquals(499, m.length)
        assertTrue(!Character.isHighSurrogate(m.last()))
        assertEquals(m, String(m.toByteArray(StandardCharsets.UTF_8), StandardCharsets.UTF_8))
        // A pair that fits whole is kept.
        val fits = "g".repeat(500 - prefix.length - 2) + "😀" + "tail"
        val k = SettleLogic.settlementMessage("A", BigDecimal.ONE, Currency.USD, fits, false)
        assertEquals(500, k.length)
        assertTrue(k.endsWith("😀"))
        val r = SettleLogic.reminderMessage("A", BigDecimal.ONE, Currency.USD, "😀".repeat(1000), false)
        assertTrue(r.length <= 500)
        assertEquals(r, String(r.toByteArray(StandardCharsets.UTF_8), StandardCharsets.UTF_8))
        assertEquals("", SettleLogic.cap(""))
    }

    @Test fun messageAmountsAndNames() {
        assertEquals("Someone sent a friendly reminder: you owe 0.00 USD in G.", SettleLogic.reminderMessage("　", BigDecimal("0.004"), Currency.USD, "G", false))
        assertEquals("A sent a friendly reminder: you owe 1000000000000.00 EUR in G.", SettleLogic.reminderMessage("A", BigDecimal("1E+12"), Currency.EUR, "G", false))
        assertEquals("A posted a settlement payment of 3 JPY with you in G.", SettleLogic.settlementMessage("A", BigDecimal("2.5"), Currency.JPY, "G", false))
        // The group name is not interpreted in any way.
        assertEquals("A posted a settlement payment of 1.00 USD with you in %s {3} \$1.", SettleLogic.settlementMessage("A", BigDecimal.ONE, Currency.USD, "%s {3} \$1", false))
        // Direct groups never mention the group, whatever its name.
        assertEquals("A posted a settlement payment of 1.00 USD with you.", SettleLogic.settlementMessage("A", BigDecimal.ONE, Currency.USD, "Secret", true))
    }

    @Test fun settlementRowKeepsHostileTextAsData() {
        val row = SettleApi.settlementNotification("u\"1", "me", "g", 1L, "line1\nline2 \"q\" \\ 😀")
        val parsed = Json.parseToJsonElement(row.toString()) as JsonObject
        assertEquals(row, parsed)
        assertEquals(setOf("user_id", "sender_id", "type", "kind", "params", "message", "group_id"), row.keys)
    }
}
