package com.hoshizora.xpenzes.feature.notifications

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.File
import java.time.Instant

/** specs/localization.md rules 10-11. Expected sentences are built from shared/i18n/strings.json, rendered from the real strings.xml of each language. */
class NotificationRendererTest {
    private val shared: JsonObject = Json.parseToJsonElement(
        File(System.getProperty("fixtures.dir")).parentFile.resolve("i18n/strings.json").readText()
    ).jsonObject

    private val langs = listOf("en" to StringsXmlLookup.EN, "ja" to StringsXmlLookup.JA, "zh-Hans" to StringsXmlLookup.ZH_HANS, "zh-Hant" to StringsXmlLookup.ZH_HANT)

    /** The shared value for [key] in a language (English is the key itself), with {n} filled. */
    private fun expected(lang: String, key: String, vararg args: String): String {
        var text = if (lang == "en") key else (shared.getValue(key) as JsonArray)[listOf("ja", "zh-Hans", "zh-Hant").indexOf(lang)].jsonPrimitive.content
        args.forEachIndexed { i, a -> text = text.replace("{${i + 1}}", a) }
        return text
    }

    private fun obj(json: String) = Json.parseToJsonElement(json) as JsonObject
    private fun render(kind: String?, json: String?, strings: StringLookup = StringsXmlLookup.EN) =
        NotificationRenderer.text(kind, json?.let(::obj), strings)

    private val expenseAdded = """{"sender":"Alex Kim","sender_id":"u","expense_id":7,"group_id":"g","group_name":"Trip","is_direct":false,"description":"Dinner","amount":"12.50","currency":"USD"}"""
    private val settlement = """{"sender":"Alex Kim","sender_id":"u","expense_id":7,"group_id":"g","group_name":"Trip","is_direct":false,"amount":"30.00","currency":"USD"}"""
    private val settlementDirect = """{"sender":"Alex Kim","group_name":"Direct","is_direct":true,"amount":"1200","currency":"JPY"}"""
    private val reminder = """{"sender":"Alex Kim","group_name":"Trip","is_direct":false,"amount":"350","currency":"TWD"}"""
    private val reminderDirect = """{"sender":"Alex Kim","group_name":"Direct","is_direct":true,"amount":"3.00","currency":"EUR"}"""
    private val comment = """{"sender":"Alex Kim","description":"Dinner","preview":"I had the salad","group_name":"Trip"}"""

    @Test fun everyKindInAllFourLanguages() {
        for ((lang, strings) in langs) {
            fun s(k: String, vararg a: String) = expected(lang, k, *a)
            assertEquals(lang, s("{1} added \"{2}\" — your share is {3}", "Alex", "Dinner", "$12.50"), render("expense_added", expenseAdded, strings))
            assertEquals(lang, s("{1} posted a settlement payment of {2} with you in {3}.", "Alex", "$30.00", "Trip"), render("settlement", settlement, strings))
            assertEquals(lang, s("{1} posted a settlement payment of {2} with you.", "Alex", "¥1200"), render("settlement", settlementDirect, strings))
            assertEquals(lang, s("{1} sent a friendly reminder: you owe {2} in {3}.", "Alex", "NT$350", "Trip"), render("reminder", reminder, strings))
            assertEquals(lang, s("{1} sent a friendly reminder: you owe {2}.", "Alex", "€3.00"), render("reminder", reminderDirect, strings))
            assertEquals(lang, s("{1} commented on \"{2}\": {3}", "Alex", "Dinner", "I had the salad"), render("comment", comment, strings))
        }
    }

    @Test fun spotCheckLiteralSentences() {
        assertEquals("Alex added \"Dinner\" — your share is \$12.50", render("expense_added", expenseAdded))
        assertEquals("Alexさんが「Dinner」を追加しました — あなたの負担額は\$12.50です", render("expense_added", expenseAdded, StringsXmlLookup.JA))
        assertEquals("Alex 在“Trip”中记录了与你之间 \$30.00 的结算付款。", render("settlement", settlement, StringsXmlLookup.ZH_HANS))
        assertEquals("Alex 提醒你：你欠 €3.00。", render("reminder", reminderDirect, StringsXmlLookup.ZH_HANT))
    }

    @Test fun moneyUsesAppFormatForEveryCurrency() {
        fun amount(a: String, c: String) = render("expense_added", """{"sender":"A","description":"d","amount":"$a","currency":"$c"}""")
        assertEquals("A added \"d\" — your share is \$12.50", amount("12.50", "USD"))
        assertEquals("A added \"d\" — your share is ¥1200", amount("1200", "JPY"))
        assertEquals("A added \"d\" — your share is €3.00", amount("3", "EUR"))
        assertEquals("A added \"d\" — your share is £3.00", amount("3.00", "GBP"))
        assertEquals("A added \"d\" — your share is NT\$350", amount("350", "TWD"))
        assertEquals("A added \"d\" — your share is -\$3.00", amount("-3.00", "USD"))
    }

    @Test fun unknownOrNullKindFallsBack() {
        assertNull(render("reaction", expenseAdded))
        assertNull(render("chat_message", expenseAdded))
        assertNull(render(null, expenseAdded))
        assertNull(render("", expenseAdded))
        assertNull(render("EXPENSE_ADDED", expenseAdded))
    }

    @Test fun missingOrNonObjectParamsFallBack() {
        for (k in listOf("expense_added", "settlement", "reminder", "comment")) {
            assertNull(k, render(k, null))
            assertNull(k, render(k, "{}"))
        }
        assertNull(NotificationRenderer.text("settlement", null))
    }

    @Test fun senderKeyMustBePresentButMayBeNull() {
        assertNull(render("expense_added", """{"description":"d","amount":"1","currency":"USD"}"""))
        assertEquals("Someone added \"d\" — your share is \$1.00", render("expense_added", """{"sender":null,"description":"d","amount":"1","currency":"USD"}"""))
    }

    @Test fun senderFirstNameRules() {
        fun who(sender: String, strings: StringLookup = StringsXmlLookup.EN) =
            NotificationRenderer.text("comment", obj("""{"sender":$sender,"description":"D","preview":"p"}"""), strings)
        assertEquals("Alex commented on \"D\": p", who("\"Alex Kim\""))
        assertEquals("Someone commented on \"D\": p", who("null"))
        assertEquals("Someone commented on \"D\": p", who("\"\""))
        assertEquals("Someone commented on \"D\": p", who("\"   \""))
        assertEquals("Someone commented on \"D\": p", who("7"))
        assertEquals("Someone commented on \"D\": p", who("true"))
        assertEquals("Someone commented on \"D\": p", who("{\"a\":1}"))
        assertEquals("Deleted user commented on \"D\": p", who("\"Deleted user\""))
        assertEquals("削除されたユーザーさんが「D」にコメントしました: p", who("\"Deleted user\"", StringsXmlLookup.JA))
        assertEquals("誰かさんが「D」にコメントしました: p", who("null", StringsXmlLookup.JA))
        // Only the exact string is "Deleted user"; a longer name is an ordinary name (first word).
        assertEquals("Deleted commented on \"D\": p", who("\"Deleted users\""))
        // Leading whitespace of any Unicode kind is skipped; the first run ends at the next whitespace.
        assertEquals("太郎 commented on \"D\": p", who("\"\\u3000\\u3000太郎\\u3000山田\""))
        assertEquals("Alex commented on \"D\": p", who("\"\\u00a0Alex\\u2003Kim\""))
        assertEquals("Alex commented on \"D\": p", who("\"\\tAlex\\nKim\""))
        assertEquals("Alex commented on \"D\": p", who("\"Alex\\u0085Kim\""))
        assertEquals("Someone commented on \"D\": p", who("\"\\u3000 \\u2028\""))
        // U+200B (zero width space) and U+FEFF are not White_Space.
        assertEquals("A\u200bB commented on \"D\": p", who("\"A\\u200bB C\""))
        // Surrogate pairs stay whole.
        assertEquals("\uD83D\uDE00x commented on \"D\": p", who("\"\uD83D\uDE00x y\""))
    }

    @Test fun missingOrWrongTypedParamsFallBack() {
        fun exp(extra: String) = render("expense_added", """{"sender":"A",$extra}""")
        assertNull(exp(""""amount":"1","currency":"USD""""))
        assertNull(exp(""""description":"d","currency":"USD""""))
        assertNull(exp(""""description":"d","amount":"1""""))
        assertNull(exp(""""description":5,"amount":"1","currency":"USD""""))
        assertNull(exp(""""description":null,"amount":"1","currency":"USD""""))
        assertNull(exp(""""description":["d"],"amount":"1","currency":"USD""""))
        assertNull(exp(""""description":"d","amount":null,"currency":"USD""""))
        assertNull(exp(""""description":"d","amount":"1","currency":5"""))
        assertNull(exp(""""description":"d","amount":"1","currency":null"""))
        // settlement / reminder need a group name unless direct
        assertNull(render("settlement", """{"sender":"A","amount":"1","currency":"USD"}"""))
        assertNull(render("settlement", """{"sender":"A","group_name":null,"amount":"1","currency":"USD"}"""))
        assertNull(render("reminder", """{"sender":"A","group_name":3,"amount":"1","currency":"USD"}"""))
        assertNull(render("reminder", """{"sender":"A","group_name":"G","currency":"USD"}"""))
        assertNull(render("reminder", """{"sender":"A","group_name":"G","amount":"1"}"""))
        // comment needs description and preview
        assertNull(render("comment", """{"sender":"A","description":"d"}"""))
        assertNull(render("comment", """{"sender":"A","preview":"p"}"""))
        assertNull(render("comment", """{"sender":"A","description":"d","preview":1}"""))
        // empty strings are strings
        assertEquals("A commented on \"\": ", render("comment", """{"sender":"A","description":"","preview":""}"""))
    }

    @Test fun amountMustBeADecimalString() {
        fun amt(json: String) = render("reminder", """{"sender":"A","is_direct":true,"amount":$json,"currency":"USD"}""")
        assertEquals("A sent a friendly reminder: you owe \$12.50.", amt("\"12.50\""))
        assertEquals("A sent a friendly reminder: you owe \$12.00.", amt("\"12\""))
        assertEquals("A sent a friendly reminder: you owe -\$12.50.", amt("\"-12.50\""))
        assertNull("JSON number is invalid", amt("12.5"))
        assertNull(amt("12"))
        assertNull(amt("\"12.5.0\""))
        assertNull(amt("\"abc\""))
        assertNull(amt("\"\""))
        assertNull(amt("\"1e3\""))
        assertNull(amt("\" 12\""))
        assertNull(amt("\"12 \""))
        assertNull(amt("\"12\\n\""))
        assertNull(amt("\"+12\""))
        assertNull(amt("\".5\""))
        assertNull(amt("\"5.\""))
        assertNull(amt("\"1,5\""))
        assertNull(amt("\"١٢\"")) // Arabic-Indic digits are not [0-9]
        assertNull(amt("null"))
        assertNull(amt("true"))
    }

    @Test fun currencyMustBeAnExactSupportedCode() {
        fun cur(json: String) = render("reminder", """{"sender":"A","is_direct":true,"amount":"1","currency":$json}""")
        assertEquals("A sent a friendly reminder: you owe \$1.00.", cur("\"USD\""))
        assertNull("no fallback to USD", cur("\"usd\""))
        assertNull(cur("\"Usd\""))
        assertNull(cur("\"CHF\""))
        assertNull(cur("\"\""))
        assertNull(cur("\" USD\""))
        assertNull(cur("[\"USD\"]"))
    }

    @Test fun isDirectIsOnlyTrueForJsonBooleanTrue() {
        fun rem(direct: String) = render("reminder", """{"sender":"A","group_name":"G",$direct"amount":"1","currency":"USD"}""")
        assertEquals("A sent a friendly reminder: you owe \$1.00 in G.", rem(""))
        assertEquals("A sent a friendly reminder: you owe \$1.00 in G.", rem(""""is_direct":false,"""))
        assertEquals("A sent a friendly reminder: you owe \$1.00 in G.", rem(""""is_direct":"true","""))
        assertEquals("A sent a friendly reminder: you owe \$1.00 in G.", rem(""""is_direct":1,"""))
        assertEquals("A sent a friendly reminder: you owe \$1.00 in G.", rem(""""is_direct":null,"""))
        assertEquals("A sent a friendly reminder: you owe \$1.00.", rem(""""is_direct":true,"""))
        // "true" as a string with no group name stays invalid (not direct).
        assertNull(render("reminder", """{"sender":"A","is_direct":"true","amount":"1","currency":"USD"}"""))
        // Direct without a group name renders.
        assertEquals("A posted a settlement payment of \$1.00 with you.", render("settlement", """{"sender":"A","is_direct":true,"amount":"1","currency":"USD"}"""))
    }

    @Test fun userTextIsDataNotFormat() {
        val hostile = "%s %1\$s {1} {2} 100% \\ \" %d"
        for ((lang, strings) in langs) {
            val s = render("settlement", """{"sender":"Al","group_name":${Json.encodeToString(kotlinx.serialization.serializer<String>(), hostile)},"amount":"1","currency":"USD"}""", strings)
            assertEquals(lang, expected(lang, "{1} posted a settlement payment of {2} with you in {3}.", "Al", "\$1.00", hostile), s)
        }
        val e = render("expense_added", """{"sender":"%s","description":"{3} %2${'$'}s","amount":"1","currency":"USD"}""")
        assertEquals("%s added \"{3} %2\$s\" — your share is \$1.00", e)
    }

    @Test fun titleByKindThenType() {
        val en = StringsXmlLookup.EN
        fun t(kind: String?, type: String) = NotificationRenderer.title(kind, type, en)
        assertEquals("New Expense", t("expense_added", "expense"))
        assertEquals("Payment Received", t("settlement", "settlement"))
        assertEquals("Payment Reminder", t("reminder", "reminder"))
        assertEquals("New Comment", t("comment", "comment"))
        // Known kind wins over type.
        assertEquals("New Expense", t("expense_added", "other"))
        assertEquals("Payment Reminder", t("reminder", "settlement"))
        // Unknown or missing kind: by type, else Update.
        assertEquals("New Expense", t(null, "expense"))
        assertEquals("Payment Received", t(null, "settlement"))
        assertEquals("Payment Reminder", t("reaction", "reminder"))
        assertEquals("New Comment", t("reaction", "comment"))
        assertEquals("Update", t(null, "other"))
        assertEquals("Update", t("reaction", "other"))
        for ((lang, strings) in langs) {
            assertEquals(lang, expected(lang, "Payment Received"), NotificationRenderer.title("settlement", "settlement", strings))
            assertEquals(lang, expected(lang, "New Expense"), NotificationRenderer.title("expense_added", "expense", strings))
            assertEquals(lang, expected(lang, "Payment Reminder"), NotificationRenderer.title("reminder", "reminder", strings))
            assertEquals(lang, expected(lang, "New Comment"), NotificationRenderer.title("comment", "comment", strings))
            assertEquals(lang, expected(lang, "Update"), NotificationRenderer.title(null, "other", strings))
        }
    }

    @Test fun emojiByKindThenType() {
        assertEquals("\uD83E\uDDFE", NotificationRenderer.emoji("expense_added", "expense"))
        assertEquals("\uD83D\uDCB8", NotificationRenderer.emoji("settlement", "settlement"))
        assertEquals("\uD83D\uDD14", NotificationRenderer.emoji("reminder", "reminder"))
        assertEquals("\uD83D\uDCAC", NotificationRenderer.emoji("comment", "comment"))
        assertEquals("\uD83E\uDDFE", NotificationRenderer.emoji(null, "expense"))
        assertEquals("ℹ️", NotificationRenderer.emoji(null, "other"))
        assertEquals("ℹ️", NotificationRenderer.emoji("reaction", "other"))
    }

    @Test fun itemUsesRendererAndFallsBackToMessage() {
        val rendered = NotificationsApi.Item(1, "settlement", "Alex Kim posted a settlement payment of 30.00 USD with you in Trip.", Instant.EPOCH, false, "settlement", obj(settlement))
        assertEquals("Alex posted a settlement payment of \$30.00 with you in Trip.", rendered.text)
        assertEquals("Payment Received", rendered.title)
        val old = NotificationsApi.Item(2, "settlement", "English message", Instant.EPOCH, false)
        assertEquals("English message", old.text)
        assertEquals("Payment Received", old.title)
        val broken = NotificationsApi.Item(3, "reminder", "English reminder", Instant.EPOCH, false, "reminder", obj("""{"sender":"A","amount":12.5,"currency":"USD","is_direct":true}"""))
        assertEquals("English reminder", broken.text)
        assertEquals("Payment Reminder", broken.title)
    }

    @Test fun decodesRowParamsFromJsonText() {
        val row = Json.decodeFromString<JsonObject>("""{"sender":"Alex Kim","sender_id":"u1","expense_id":12,"group_id":"g","group_name":"Trip","is_direct":false,"description":"Dinner","amount":"12.50","currency":"USD"}""")
        assertEquals("Alex added \"Dinner\" — your share is \$12.50", NotificationRenderer.text("expense_added", row))
    }
}
