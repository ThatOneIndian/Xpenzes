package com.hoshizora.xpenzes.feature.notifications

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Test
import java.time.Instant

/**
 * QA: the payload shapes the live server writes (specs/localization.md "Notification kinds"), turned
 * into the [NotificationsApi.Item] the inbox shows. No network. Expected English sentences are the spec's.
 */
class NotificationLivePayloadTest {
    private val msg = "ENGLISH MESSAGE"

    private fun item(kind: String?, type: String, params: String?, message: String = msg): NotificationsApi.Item =
        NotificationsApi.Item(1, type, message, Instant.EPOCH, false, kind, params?.let { Json.parseToJsonElement(it) as? JsonObject })

    private fun text(kind: String, params: String?) = item(kind, if (kind == "expense_added") "expense" else kind, params).text

    private fun live(extra: String = "", direct: Boolean? = null, group: String = "Tokyo Trip", amount: String = "20.00", currency: String = "USD", sender: String = "\"Jane Doe\"") =
        """{"sender":$sender,"sender_id":"5f3b7a8e-0000-4000-8000-000000000001","expense_id":345,"group_id":"g1","group_name":"$group","amount":"$amount","currency":"$currency"${direct?.let { ""","is_direct":$it""" } ?: ""}$extra}"""

    // Direct groups

    @Test fun directSettlementWithGroupNameDirectUsesTheNoGroupSentence() {
        val out = item("settlement", "settlement", live(direct = true, group = "Direct"))
        assertEquals("Jane posted a settlement payment of \$20.00 with you.", out.text)
        assertFalse(out.text.contains("Direct"))
        assertEquals("Payment Received", out.title)
    }

    @Test fun directReminderWithGroupNameDirectUsesTheNoGroupSentence() {
        assertEquals("Jane sent a friendly reminder: you owe \$20.00.", text("reminder", live(direct = true, group = "Direct")))
    }

    @Test fun groupNameDirectInARealGroupStillShowsTheGroup() {
        assertEquals("Jane posted a settlement payment of \$20.00 with you in Direct.", text("settlement", live(direct = false, group = "Direct")))
    }

    @Test fun directSentencesInEveryLanguageNeverShowDirect() {
        val params = live(direct = true, group = "Direct", amount = "1500", currency = "JPY")
        for (kind in listOf("settlement", "reminder")) {
            for (lang in listOf(StringsXmlLookup.EN, StringsXmlLookup.JA, StringsXmlLookup.ZH_HANS, StringsXmlLookup.ZH_HANT)) {
                val s = NotificationRenderer.text(kind, Json.parseToJsonElement(params) as JsonObject, lang)!!
                assertFalse("$kind: $s", s.contains("Direct"))
                assertFalse(s.contains("{") || s.contains("%"))
            }
        }
    }

    // is_direct shapes

    @Test fun isDirectShapes() {
        // Only the JSON boolean true is direct; a string "true" is not, so the group name is used.
        assertEquals("Jane posted a settlement payment of \$20.00 with you in Direct.", text("settlement", live(""","is_direct":"true"""", group = "Direct")))
        assertEquals("Jane sent a friendly reminder: you owe \$20.00 in Tokyo Trip.", text("reminder", live(""","is_direct":"false"""")))
        assertEquals("Jane posted a settlement payment of \$20.00 with you in Tokyo Trip.", text("settlement", live(""","is_direct":1""")))
        // Absent = false: needs the group name.
        assertEquals("Jane sent a friendly reminder: you owe \$20.00 in Tokyo Trip.", text("reminder", live()))
        assertEquals(msg, text("reminder", """{"sender":"A","amount":"1.00","currency":"USD"}"""))
        assertEquals(msg, text("reminder", """{"sender":"A","amount":"1.00","currency":"USD","is_direct":"true"}"""))
    }

    // expense_id

    @Test fun expenseIdAsNumberStringOrOddIsIgnoredByRendering() {
        for (id in listOf("345", "\"345\"", "null", "1.5", "[1]", "99999999999999999999")) {
            val params = live().replace("\"expense_id\":345", "\"expense_id\":$id")
            assertEquals("expense_id $id", "Jane posted a settlement payment of \$20.00 with you in Tokyo Trip.", text("settlement", params))
        }
    }

    // Amounts

    @Test fun tooManyDecimalsForZeroDecimalCurrenciesRound() {
        assertEquals("Jane posted a settlement payment of ¥1501 with you.", text("settlement", live(direct = true, amount = "1500.5", currency = "JPY")))
        assertEquals("Jane posted a settlement payment of ¥1500 with you.", text("settlement", live(direct = true, amount = "1500.49", currency = "JPY")))
        assertEquals("Jane sent a friendly reminder: you owe NT\$351.", text("reminder", live(direct = true, amount = "350.5", currency = "TWD")))
        assertEquals("Jane added \"Ramen\" — your share is ¥1501", text("expense_added", live(""","description":"Ramen"""", amount = "1500.5", currency = "JPY")))
    }

    @Test fun nonNumericAmountsFallBackToTheMessageOnEveryKind() {
        val bad = listOf("abc", "1,500", "", "12.50 USD", "\$12.50", "NaN", "Infinity", "0x1F", "1e2", "{1}", "{3}", "%s", "+5", "12.", ".5")
        for (amount in bad) {
            for ((kind, extra) in listOf("expense_added" to ""","description":"R"""", "settlement" to "", "reminder" to "")) {
                val out = text(kind, live(extra, direct = true, amount = amount))
                assertEquals("$kind amount '$amount'", msg, out)
            }
        }
    }

    @Test fun negativeAmountRendersLikeTheServerWithoutBreaking() {
        // The server's money text accepts a leading minus; the renderer follows it (no raw placeholder, no crash).
        assertEquals("Jane sent a friendly reminder: you owe -\$12.50.", text("reminder", live(direct = true, amount = "-12.50")))
    }

    @Test fun unknownCurrencyCodesFallBack() {
        for (code in listOf("CHF", "XXX", "BTC", "usd", "US", "")) {
            assertEquals("currency '$code'", msg, text("reminder", live(direct = true, currency = code)))
        }
        assertEquals(msg, text("reminder", """{"sender":"A","amount":"1.00","currency":null,"is_direct":true}"""))
        for (code in listOf("USD", "JPY", "EUR", "GBP", "TWD")) assertNotEquals(code, msg, text("reminder", live(direct = true, amount = "5", currency = code)))
    }

    // Sender, extras, long text

    @Test fun nullSenderReadsAsSomeoneOnEveryKind() {
        assertEquals("Someone added \"R\" — your share is \$20.00", text("expense_added", live(""","description":"R"""", sender = "null")))
        assertEquals("Someone posted a settlement payment of \$20.00 with you.", text("settlement", live(direct = true, sender = "null")))
        assertEquals("Someone sent a friendly reminder: you owe \$20.00 in Tokyo Trip.", text("reminder", live(sender = "null")))
        assertEquals("Someone commented on \"d\": p", text("comment", """{"sender":null,"description":"d","preview":"p"}"""))
    }

    @Test fun unexpectedExtraKeysAreIgnored() {
        val extras = ""","future":{"a":[1,2,{"b":null}]},"tags":["x"],"is_group":3,"version":2"""
        assertEquals("Jane posted a settlement payment of \$20.00 with you in Tokyo Trip.", text("settlement", live(extras)))
        assertEquals("Jane added \"Ramen\" — your share is \$20.00", text("expense_added", live("""$extras,"description":"Ramen"""")))
    }

    @Test fun veryLongDescriptionAndPreviewRenderVerbatim() {
        val long = "寿司 ".repeat(20_000)
        assertEquals("Jane added \"$long\" — your share is \$20.00", text("expense_added", live(""","description":"$long"""")))
        assertEquals("Jane commented on \"d\": $long", text("comment", """{"sender":"Jane Doe","description":"d","preview":"$long"}"""))
    }

    // kind / params / type combinations

    @Test fun kindWithNullParamsShowsTheMessageWithTheKindTitle() {
        for (params in listOf(null, "null", "[]", "\"x\"", "5", "true")) {
            val out = item("settlement", "settlement", params)
            assertEquals("params $params", msg, out.text)
            assertEquals("Payment Received", out.title)
            assertEquals("💸", out.emoji)
        }
    }

    @Test fun kindAndTypeMismatchFollowTheKind() {
        val out = item("reminder", "expense", live(direct = true))
        assertEquals("Payment Reminder", out.title)
        assertEquals("🔔", out.emoji)
        assertEquals("Jane sent a friendly reminder: you owe \$20.00.", out.text)
        // Unknown kind: the type decides, the message is shown, params are not used.
        val unknown = item("future_kind", "reminder", live(direct = true))
        assertEquals("Payment Reminder", unknown.title)
        assertEquals("🔔", unknown.emoji)
        assertEquals(msg, unknown.text)
    }

    @Test fun oldRowWithNullKindIgnoresParams() {
        val out = item(null, "settlement", live(direct = true), "Jane Doe posted a settlement payment of 20.00 USD with you.")
        assertEquals("Jane Doe posted a settlement payment of 20.00 USD with you.", out.text)
        assertEquals("Payment Received", out.title)
        assertEquals("💸", out.emoji)
        val none = item(null, "expense", null, "old text")
        assertEquals("old text", none.text)
        assertEquals("New Expense", none.title)
    }

    @Test fun everyKindSurvivesEveryParamShape() {
        val shapes = listOf(null, "null", "{}", "[]", "\"s\"", "0", "false", """{"sender":{"a":1}}""",
            """{"sender":[],"amount":{},"currency":[],"description":{},"preview":0,"group_name":[],"is_direct":{}}""")
        for (kind in listOf("expense_added", "settlement", "reminder", "comment", "bogus")) {
            for (params in shapes) assertEquals("$kind $params", msg, text(kind, params))
        }
    }
}
