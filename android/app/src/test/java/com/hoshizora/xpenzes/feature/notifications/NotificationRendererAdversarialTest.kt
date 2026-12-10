package com.hoshizora.xpenzes.feature.notifications

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Edge cases checked against the server's render_notification / _money_text
 * (supabase/migrations/20261209120000_notification-language.sql); expected values are what
 * Postgres produces (round() is half away from zero, abs() text has no exponent).
 */
class NotificationRendererAdversarialTest {
    private val en = StringsXmlLookup.EN
    private fun obj(json: String) = Json.parseToJsonElement(json) as JsonObject
    private fun money(amount: String, cur: String) =
        NotificationRenderer.text("settlement", obj("""{"sender":"A","is_direct":true,"amount":"$amount","currency":"$cur"}"""), en)
            ?.removePrefix("A posted a settlement payment of ")?.removeSuffix(" with you.")

    @Test fun moneyRoundingMatchesServerMoneyText() {
        assertEquals("\$0.01", money("0.005", "USD"))
        assertEquals("-\$0.01", money("-0.005", "USD"))
        assertEquals("\$0.00", money("-0.004", "USD"))
        assertEquals("\$0.00", money("-0", "USD"))
        assertEquals("\$0.00", money("0", "USD"))
        assertEquals("¥0", money("-0.4", "JPY"))
        assertEquals("¥1", money("0.5", "JPY"))
        assertEquals("¥3", money("2.5", "JPY"))
        assertEquals("-NT\$3", money("-2.5", "TWD"))
        assertEquals("¥1200", money("1200.00", "JPY"))
        assertEquals("\$2.00", money("1.999", "USD"))
        assertEquals("\$7.50", money("007.5", "USD"))
        assertEquals("£0.10", money("0.1", "GBP"))
        assertEquals("€10.00", money("9.995", "EUR"))
        assertEquals("\$1000000000000000000000000.00", money("999999999999999999999999.999", "USD"))
        assertEquals("¥" + "9".repeat(4000), money("9".repeat(4000), "JPY"))
        assertEquals("\$1." + "0".repeat(1) + "0", money("1." + "0".repeat(5000), "USD"))
        assertEquals("-\$" + "1".repeat(300) + ".00", money("-" + "1".repeat(300), "USD"))
    }

    @Test fun oddJsonTypesInPlaceOfStringsFallBack() {
        val bad = listOf("""{"a":1}""", """["x"]""", "7", "true", "null", "1.5")
        for (b in bad) {
            assertNull("amount=$b", NotificationRenderer.text("reminder", obj("""{"sender":"A","is_direct":true,"amount":$b,"currency":"USD"}"""), en))
            assertNull("currency=$b", NotificationRenderer.text("reminder", obj("""{"sender":"A","is_direct":true,"amount":"1","currency":$b}"""), en))
            assertNull("description=$b", NotificationRenderer.text("expense_added", obj("""{"sender":"A","description":$b,"amount":"1","currency":"USD"}"""), en))
            assertNull("preview=$b", NotificationRenderer.text("comment", obj("""{"sender":"A","description":"d","preview":$b}"""), en))
            assertNull("group=$b", NotificationRenderer.text("settlement", obj("""{"sender":"A","group_name":$b,"amount":"1","currency":"USD"}"""), en))
        }
        // A non-string sender is "Someone", not a fallback (server: v_name stays null).
        for (b in bad) assertEquals("Someone commented on \"d\": p", NotificationRenderer.text("comment", obj("""{"sender":$b,"description":"d","preview":"p"}"""), en))
    }

    @Test fun extraAndUnrelatedParamsAreIgnored() {
        val p = obj("""{"sender":"A","description":"d","amount":"1","currency":"USD","preview":5,"expense_id":"x","group_name":{"deep":[1,{"x":null}]},"zzz":[],"is_direct":"yes"}""")
        assertEquals("A added \"d\" — your share is \$1.00", NotificationRenderer.text("expense_added", p, en))
        assertNull("other kinds still need their own params", NotificationRenderer.text("comment", p, en))
        assertNull(NotificationRenderer.text("settlement", p, en))
    }

    @Test fun deletedUserWithSurroundingWhitespaceIsAnOrdinaryName() {
        fun who(sender: String) = NotificationRenderer.text("comment", obj("""{"sender":${Json.encodeToString(kotlinx.serialization.serializer<String>(), sender)},"description":"d","preview":"p"}"""), en)
        assertEquals("Deleted user commented on \"d\": p", who("Deleted user"))
        assertEquals("Deleted commented on \"d\": p", who(" Deleted user"))
        assertEquals("Deleted commented on \"d\": p", who("Deleted user "))
        assertEquals("Deleted commented on \"d\": p", who("Deleted user\n"))
        assertEquals("Deleted commented on \"d\": p", who(" Deleted user"))
        assertEquals("deleted commented on \"d\": p", who("deleted user"))
        assertEquals("Deleted commented on \"d\": p", who("Deleted  user"))
    }

    @Test fun emojiAndSurrogateNames() {
        fun who(sender: String) = NotificationRenderer.text("comment", obj("""{"sender":${Json.encodeToString(kotlinx.serialization.serializer<String>(), sender)},"description":"d","preview":"p"}"""), en)
        assertEquals("👨‍👩‍👧 commented on \"d\": p", who("👨‍👩‍👧 Family"))
        assertEquals("🇯🇵 commented on \"d\": p", who("  🇯🇵 Japan"))
        assertEquals("😀 commented on \"d\": p", who("😀"))
        assertEquals("Someone commented on \"d\": p", who("     "))
        // A lone surrogate is data: no crash, kept as is.
        assertEquals("\uD83D commented on \"d\": p", who("\uD83D x"))
        assertEquals("\uDE00 commented on \"d\": p", who("\uDE00"))
        // A long run of whitespace then a name, and a name that is one huge word.
        assertEquals("X commented on \"d\": p", who(" ".repeat(100000) + "X y"))
        val huge = "N".repeat(200000)
        assertEquals("$huge commented on \"d\": p", who("$huge tail"))
    }

    @Test fun hugeDescriptionsAndPreviewsRender() {
        val big = "é".repeat(500000)
        val s = NotificationRenderer.text("comment", obj("""{"sender":"A","description":"$big","preview":"$big"}"""), en)
        assertEquals("A commented on \"$big\": $big", s)
        // Emoji and combining marks in description / group.
        assertEquals("A posted a settlement payment of \$1.00 with you in 🍣 é \"x\".",
            NotificationRenderer.text("settlement", obj("""{"sender":"A","group_name":"🍣 é \"x\"","amount":"1","currency":"USD"}"""), en))
    }

    @Test fun kindIsMatchedExactly() {
        val p = obj("""{"sender":"A","description":"d","preview":"p"}""")
        for (k in listOf(" comment", "comment ", "Comment", "comment\n", "comments", "comment\u0000")) assertNull(k, NotificationRenderer.text(k, p, en))
        assertEquals("Update", NotificationRenderer.title(" comment", " comment", en))
        assertEquals("ℹ️", NotificationRenderer.emoji("x", "y"))
    }

    @Test fun commentNotificationWrapperOnlyRendersComments() {
        val p = obj("""{"sender":"A","description":"d","preview":"p","amount":"1","currency":"USD"}""")
        assertNull(com.hoshizora.xpenzes.feature.notifications.CommentNotification.render("expense_added", p))
    }

    @Test fun isDirectTrueIgnoresMissingGroupButNeverRequiresOne() {
        assertEquals("A sent a friendly reminder: you owe \$1.00.",
            NotificationRenderer.text("reminder", obj("""{"sender":"A","group_name":{"x":1},"is_direct":true,"amount":"1","currency":"USD"}"""), en))
    }
}
