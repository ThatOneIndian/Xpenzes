package com.hoshizora.xpenzes.core.l10n

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath
import java.io.File
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** specs/localization.md: every language has every string, with the same placeholders. */
class LocalizationTest {
    private val res = File(System.getProperty("strings.file")!!).parentFile.parentFile

    /** name -> text (plurals: their `other` form). */
    private fun strings(folder: String): Map<String, String> {
        val root = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(File(res, "$folder/strings.xml")).documentElement
        val out = mutableMapOf<String, String>()
        val strings = root.getElementsByTagName("string")
        for (i in 0 until strings.length) {
            val e = strings.item(i) as org.w3c.dom.Element
            out[e.getAttribute("name")] = e.textContent
        }
        val plurals = root.getElementsByTagName("plurals")
        for (i in 0 until plurals.length) {
            val e = plurals.item(i) as org.w3c.dom.Element
            val items = e.getElementsByTagName("item")
            for (j in 0 until items.length) {
                val item = items.item(j) as org.w3c.dom.Element
                if (item.getAttribute("quantity") == "other") out[e.getAttribute("name")] = item.textContent
            }
        }
        return out
    }

    private fun placeholders(text: String) = Regex("%(\\d)\\\$s").findAll(text).map { it.value }.toSet()

    @Test fun everyLanguageHasEveryStringWithTheSamePlaceholders() {
        val english = strings("values")
        assertTrue(english.size > 300)
        for (folder in listOf("values-ja", "values-b+zh+Hans", "values-b+zh+Hant")) {
            val other = strings(folder)
            assertEquals("$folder names", english.keys, other.keys)
            for ((name, text) in english) {
                val translated = other.getValue(name)
                assertTrue("$folder $name is empty", translated.isNotBlank())
                assertEquals("$folder $name placeholders", placeholders(text), placeholders(translated))
            }
        }
    }

    @Test fun traditionalUsesTaiwanWording() {
        val hant = strings("values-b+zh+Hant").values.joinToString()
        assertTrue(hant.contains("設定"))
        listOf("账", "设置", "帐户").forEach { assertTrue("Simplified \"$it\" in zh-Hant", !hant.contains(it)) }
    }

    @Test fun phoneLanguagesMapToShippedOnes() {
        val cases = mapOf(
            "en-GB" to AppLanguage.En, "ja-JP" to AppLanguage.Ja,
            "zh-CN" to AppLanguage.ZhHans, "zh-SG" to AppLanguage.ZhHans, "zh-Hans-HK" to AppLanguage.ZhHans,
            "zh-TW" to AppLanguage.ZhHant, "zh-HK" to AppLanguage.ZhHant, "zh-MO" to AppLanguage.ZhHant, "zh-Hant" to AppLanguage.ZhHant,
        )
        cases.forEach { (tag, language) -> assertEquals(tag, language, AppLanguage.of(Locale.forLanguageTag(tag))) }
        assertNull(AppLanguage.of(Locale.FRENCH))
    }

    @Test fun pickerIdsAndNamesMatchIos() {
        assertEquals(
            listOf("language_option_system", "language_option_en", "language_option_ja", "language_option_zh-Hans", "language_option_zh-Hant"),
            AppLanguage.entries.map { it.testTag },
        )
        assertEquals(listOf("English", "日本語", "简体中文", "繁體中文"), AppLanguage.shipped.map { it.nativeName })
    }

    @Test fun englishTextInUnitTests() {
        assertEquals("Remaining: 25%", str(R.string.remaining_n_percent, "25"))
        assertEquals("across 1 group", strPlural(R.plurals.across_n_groups, 1))
        assertEquals("across 3 groups", strPlural(R.plurals.across_n_groups, 3))
        assertEquals("Missing Info", ExpenseMath.ValidationError.MissingInfo.title)
    }

    @Test fun debtsAreWholeSentences() {
        assertEquals("You owe Jane", debtSentence("You", "Jane", debtorIsMe = true, creditorIsMe = false))
        assertEquals("Jane owes you", debtSentence("Jane", "You", debtorIsMe = false, creditorIsMe = true))
        assertEquals("Jane owes Sam", debtSentence("Jane", "Sam", debtorIsMe = false, creditorIsMe = false))
    }
}
