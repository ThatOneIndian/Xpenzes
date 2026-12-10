package com.hoshizora.xpenzes.feature.paylinks

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.core.money.Currency
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** Runs every case of every section of shared/fixtures/payLinks.json (specs/pay-links.md). */
class PayLinksFixtureTest {
    private val fixture = Fixtures.load("payLinks.json")

    private fun cases(section: String): List<JsonObject> = (fixture[section] as JsonArray).map { it.jsonObject }
    private fun JsonObject.s(key: String) = getValue(key).jsonPrimitive.content
    private fun kind(c: JsonObject) = PayKind.of(c.s("kind")) ?: error("unknown kind ${c.s("kind")}")

    @Test fun handles() {
        val all = cases("handles")
        assertEquals("handles count", 56, all.size)
        PayKind.entries.forEach { k -> assertTrue("at least 18 handle cases for ${k.code}", all.count { kind(it) == k } >= 18) }
        all.forEach { c ->
            val k = kind(c)
            val got = PayLinksLogic.check(k, c.s("input"))
            val label = "${k.code} '${c.s("input")}'"
            if (c.getValue("valid").jsonPrimitive.boolean) {
                assertEquals(label, HandleCheck.Valid(c.s("normalized")), got)
            } else {
                assertEquals(label, HandleCheck.Invalid(HandleError.entries.first { it.key == c.s("error") }), got)
            }
        }
    }

    @Test fun display() {
        val all = cases("display")
        assertEquals("display count", 3, all.size)
        all.forEach { c -> assertEquals(c.s("expected"), PayLinksLogic.displayHandle(kind(c), c.s("handle"))) }
    }

    @Test fun encoding() {
        val all = cases("encoding")
        assertEquals("encoding count", 33, all.size)
        all.forEach { c -> assertEquals("'${c.s("input")}'", c.s("expected"), PayLinksLogic.percentEncode(c.s("input"))) }
    }

    @Test fun amounts() {
        val all = cases("amounts")
        assertEquals("amounts count", 20, all.size)
        all.forEach { c ->
            assertEquals("${c.s("amount")} ${c.s("currency")}", c.s("expected"),
                PayLinksLogic.formatAmount(BigDecimal(c.s("amount")), Currency.of(c.s("currency"))))
        }
    }

    @Test fun notes() {
        val all = cases("notes")
        assertEquals("notes count", 13, all.size)
        all.forEach { c -> assertEquals("'${c.s("groupName")}'", c.s("expected"), PayLinksLogic.noteText(c.s("groupName"))) }
    }

    @Test fun links() {
        val all = cases("links")
        assertEquals("links count", 39, all.size)
        all.forEach { c ->
            val ctx = LinkContext.entries.first { it.key == c.s("context") }
            val link = PayLinksLogic.buildPayLink(kind(c), c.s("handle"), BigDecimal(c.s("amount")), Currency.of(c.s("currency")), c.s("groupName"), ctx)
            val name = c.s("name")
            assertEquals("$name: url", c.s("url"), link.url)
            assertEquals("$name: amountPrefilled", c.getValue("amountPrefilled").jsonPrimitive.boolean, link.amountPrefilled)
            val note = c.getValue("amountNote")
            assertEquals("$name: amountNote", if (note is JsonNull) null else note.jsonPrimitive.content, link.amountNote?.key)
        }
    }

    @Test fun allSpecSectionsArePresent() {
        assertTrue(fixture.keys.containsAll(listOf("handles", "display", "encoding", "amounts", "notes", "links")))
    }
}
