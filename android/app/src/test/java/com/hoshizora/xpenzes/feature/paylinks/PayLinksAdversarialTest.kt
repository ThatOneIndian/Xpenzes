package com.hoshizora.xpenzes.feature.paylinks

import com.hoshizora.xpenzes.core.money.Currency
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.math.BigDecimal

/** Adversarial edges of the pure logic (specs/pay-links.md rules 3, 10-15). */
class PayLinksAdversarialTest {
    private val d = { s: String -> BigDecimal(s) }
    private fun invalid(kind: PayKind, input: String, error: HandleError) =
        assertEquals("${kind.code} '${input.map { "U+%04X".format(it.code) }}'", HandleCheck.Invalid(error), PayLinksLogic.check(kind, input))

    // ---- handle normalization (rule 3)

    @Test fun onlyOneSigilIsStrippedAndOnlyForItsOwnKind() {
        invalid(PayKind.Venmo, "@@abcde", HandleError.InvalidCharacters)
        invalid(PayKind.CashApp, "\$\$abc", HandleError.InvalidCharacters)
        invalid(PayKind.Venmo, "@ abcde", HandleError.InvalidCharacters) // trim happens before the sigil, not after
        invalid(PayKind.Venmo, "\$abcde", HandleError.InvalidCharacters)
        invalid(PayKind.CashApp, "@abc", HandleError.InvalidCharacters)
        invalid(PayKind.PayPal, "@abc", HandleError.InvalidCharacters)
        invalid(PayKind.PayPal, "\$abc", HandleError.InvalidCharacters)
        invalid(PayKind.Venmo, "@", HandleError.Empty)
    }

    @Test fun sigilOnlyAfterTrimIsEmpty() {
        // " $ " trims to "$", the sigil goes, nothing is left.
        assertEquals(HandleCheck.Invalid(HandleError.Empty), PayLinksLogic.check(PayKind.CashApp, " \$ "))
    }

    @Test fun onlyAsciiWhitespaceIsTrimmed() {
        listOf(" ", "　", "​", " ", "﻿", "\u0085", "\u000E", "\u001F").forEach { ws ->
            invalid(PayKind.Venmo, ws + "abcde", HandleError.InvalidCharacters)
            invalid(PayKind.Venmo, "abcde" + ws, HandleError.InvalidCharacters)
            invalid(PayKind.PayPal, ws + "abc", HandleError.InvalidCharacters)
        }
        // U+0009-U+000D and U+0020 all are trimmed.
        (0x09..0x0D).map { it.toChar().toString() }.plus(" ").forEach { ws ->
            assertEquals(HandleCheck.Valid("abcde"), PayLinksLogic.check(PayKind.Venmo, ws + "abcde" + ws))
        }
        invalid(PayKind.Venmo, "", HandleError.Empty)
        invalid(PayKind.Venmo, " \t\r\n\u000B\u000C ", HandleError.Empty)
        invalid(PayKind.PayPal, " ", HandleError.InvalidCharacters)
    }

    @Test fun fullWidthCombiningNulEmojiAndSurrogatesAreInvalidCharacters() {
        invalid(PayKind.Venmo, "ａｂｃｄｅ", HandleError.InvalidCharacters)
        invalid(PayKind.Venmo, "＠abcde", HandleError.InvalidCharacters)
        invalid(PayKind.CashApp, "＄abc", HandleError.InvalidCharacters)
        invalid(PayKind.PayPal, "ａ", HandleError.InvalidCharacters)
        invalid(PayKind.Venmo, "abcd́e", HandleError.InvalidCharacters) // combining acute
        invalid(PayKind.Venmo, "abcd\u0000", HandleError.InvalidCharacters)
        invalid(PayKind.PayPal, "\u0000", HandleError.InvalidCharacters)
        invalid(PayKind.Venmo, "abcde😀", HandleError.InvalidCharacters)
        invalid(PayKind.Venmo, "abcde\uD800", HandleError.InvalidCharacters) // lone surrogate
        invalid(PayKind.Venmo, "abcde􏿿", HandleError.InvalidCharacters) // U+10FFFF
        invalid(PayKind.Venmo, "abcdé", HandleError.InvalidCharacters)
        invalid(PayKind.Venmo, "abc.de", HandleError.InvalidCharacters)
        invalid(PayKind.PayPal, "alice-pp", HandleError.InvalidCharacters)
        invalid(PayKind.PayPal, "alice_pp", HandleError.InvalidCharacters)
        invalid(PayKind.CashApp, "ab cd", HandleError.InvalidCharacters)
        // invalid characters win over length, in the specified order
        invalid(PayKind.Venmo, "é".repeat(100), HandleError.InvalidCharacters)
        invalid(PayKind.Venmo, "a".repeat(31), HandleError.TooLong)
        invalid(PayKind.Venmo, "a".repeat(10_000), HandleError.TooLong)
        invalid(PayKind.CashApp, "1".repeat(21), HandleError.TooLong) // too_long wins over needs_letter
        invalid(PayKind.PayPal, "a".repeat(21), HandleError.TooLong)
        invalid(PayKind.Venmo, "ab_-", HandleError.TooShort)
        invalid(PayKind.CashApp, "123", HandleError.NeedsLetter)
    }

    @Test fun boundaryLengthsAreExact() {
        assertEquals(HandleCheck.Valid("a".repeat(30)), PayLinksLogic.check(PayKind.Venmo, "@" + "a".repeat(30)))
        assertEquals(HandleCheck.Valid("a".repeat(5)), PayLinksLogic.check(PayKind.Venmo, "aaaaa"))
        assertEquals(HandleCheck.Valid("a"), PayLinksLogic.check(PayKind.CashApp, "\$a"))
        assertEquals(HandleCheck.Valid("1".repeat(19) + "a"), PayLinksLogic.check(PayKind.CashApp, "1".repeat(19) + "a"))
        assertEquals(HandleCheck.Valid("-_-_-"), PayLinksLogic.check(PayKind.Venmo, "-_-_-"))
        assertEquals("typed case kept", HandleCheck.Valid("AbCdE"), PayLinksLogic.check(PayKind.Venmo, "@AbCdE"))
    }

    // ---- percentEncode (rule 15)

    @Test fun percentEncodeHandlesEveryUnicodeShapeAsUtf8() {
        assertEquals("%00", PayLinksLogic.percentEncode("\u0000"))
        assertEquals("%F4%8F%BF%BF", PayLinksLogic.percentEncode("􏿿")) // U+10FFFF
        assertEquals("e%CC%81", PayLinksLogic.percentEncode("é")) // NFD kept as typed, not normalized
        assertEquals("%C3%A9", PayLinksLogic.percentEncode("é"))
        // family emoji: man ZWJ woman ZWJ girl
        assertEquals("%F0%9F%91%A8%E2%80%8D%F0%9F%91%A9%E2%80%8D%F0%9F%91%A7",
            PayLinksLogic.percentEncode("👨‍👩‍👧"))
        assertEquals("%F0%9F%87%AF%F0%9F%87%B5", PayLinksLogic.percentEncode("🇯🇵"))
        assertEquals("%EF%BC%8B", PayLinksLogic.percentEncode("＋")) // full-width plus is not '+'
        assertEquals("%0A%0D%09", PayLinksLogic.percentEncode("\n\r\t"))
        assertEquals("%25%26%23%3F%2B%3D%2F%3A%20%22%27%3C%3E%5C", PayLinksLogic.percentEncode("%&#?+=/: \"'<>\\"))
        assertEquals("", PayLinksLogic.percentEncode(""))
    }

    @Test fun percentEncodeOutputIsOnlyUnreservedAndUppercasePercentTriplets() {
        val everything = (0..0xD7FF).map { it.toChar() }.joinToString("") + "😀􏿿"
        val out = PayLinksLogic.percentEncode(everything)
        // (a manual scan: a regex with a big alternation group overflows the stack on this much text)
        var k = 0
        while (k < out.length) {
            val ch = out[k]
            if (ch == '%') { assertTrue("bad escape at $k", out.substring(k + 1, k + 3).all { it in '0'..'9' || it in 'A'..'F' }); k += 3 }
            else { assertTrue("char '$ch' must have been encoded", ch in 'A'..'Z' || ch in 'a'..'z' || ch in '0'..'9' || ch in "-._~"); k++ }
        }
        // and it round-trips back to the UTF-8 bytes
        val bytes = java.io.ByteArrayOutputStream()
        var i = 0
        while (i < out.length) { if (out[i] == '%') { bytes.write(out.substring(i + 1, i + 3).toInt(16)); i += 3 } else { bytes.write(out[i].code); i++ } }
        assertEquals(everything, bytes.toByteArray().toString(Charsets.UTF_8))
    }

    // ---- noteText (rule 14)

    @Test fun noteIsCutAtOneHundredCodePointsOnEveryAlignment() {
        for (prefix in 0..6) {
            val name = "a".repeat(prefix) + "😀".repeat(150)
            val note = PayLinksLogic.noteText(name)
            assertEquals("prefix $prefix", 100, note.codePointCount(0, note.length))
            assertFalse(Character.isHighSurrogate(note.last()))
            // never an unpaired surrogate anywhere
            var i = 0
            while (i < note.length) {
                val c = note[i]
                if (Character.isHighSurrogate(c)) { assertTrue(Character.isLowSurrogate(note[i + 1])); i += 2 } else { assertFalse(Character.isLowSurrogate(c)); i++ }
            }
        }
    }

    @Test fun noteEdgeCases() {
        assertEquals("Xpenzes", PayLinksLogic.noteText(""))
        assertEquals("Xpenzes", PayLinksLogic.noteText(" \t\r\n\u000B\u000C "))
        assertEquals("Xpenzes: a b", PayLinksLogic.noteText("  a \t\n\r b  "))
        assertEquals("only ASCII runs collapse", "Xpenzes: a  b", PayLinksLogic.noteText("a  b"))
        assertEquals("NBSP-only name is not empty", "Xpenzes:  ", PayLinksLogic.noteText(" "))
        assertEquals(100, PayLinksLogic.noteText("x".repeat(10_000)).length)
        assertEquals("exactly 100 is not cut", 100, PayLinksLogic.noteText("x".repeat(91)).length)
        assertEquals("101 is cut", 100, PayLinksLogic.noteText("x".repeat(92)).length)
        assertEquals("Xpenzes: \u0000", PayLinksLogic.noteText("\u0000"))
        assertEquals("%00", PayLinksLogic.percentEncode(PayLinksLogic.noteText("\u0000")).substringAfterLast("%20"))
        assertEquals("Xpenzes: 􏿿", PayLinksLogic.noteText("􏿿"))
        // family ZWJ sequence counts every scalar; the cut may split a grapheme but never a surrogate pair
        val family = "👨‍👩‍👧"
        val note = PayLinksLogic.noteText(family.repeat(30))
        assertEquals(100, note.codePointCount(0, note.length))
    }

    // ---- settleAmount (rule 10)

    @Test fun settleAmountRejectsJunkAndKeepsTheDebtExactly() {
        val debt = d("30.00")
        listOf("", " ", "abc", "1,000.50", "1.000,50", "1.2.3", "1,2,3", "--5", "+5", "1e3", "0x10", "٣٠", "５", "5 0", "NaN", "Infinity", ".", ",", "-", "-0", "0", "0.00", "0.004", "-5", "-.5",
            "1".repeat(13), "999999999999999999999999", "30.005", "30.01", "31", "30,01", "\u0000").forEach {
            assertEquals("'$it'", debt, PayLinksLogic.settleAmount(it, debt, Currency.USD))
        }
        assertEquals(d("30.00"), PayLinksLogic.settleAmount("30.004", debt, Currency.USD)) // rounds down to the debt
        assertEquals(d("12.50"), PayLinksLogic.settleAmount(" 12.5 ", debt, Currency.USD))
        assertEquals(d("12.50"), PayLinksLogic.settleAmount("12,5", debt, Currency.USD))
        assertEquals(d("0.50"), PayLinksLogic.settleAmount(".5", debt, Currency.USD))
        assertEquals(d("5.00"), PayLinksLogic.settleAmount("5.", debt, Currency.USD))
        assertEquals(d("0.01"), PayLinksLogic.settleAmount("0.005", debt, Currency.USD)) // HALF_UP to the smallest unit
        assertEquals(d("999999999999").let { it }, PayLinksLogic.settleAmount("999999999999", d("999999999999"), Currency.USD).setScale(0))
    }

    @Test fun settleAmountRespectsZeroDecimalCurrencies() {
        assertEquals(d("1"), PayLinksLogic.settleAmount("0.5", d("1200"), Currency.JPY))
        assertEquals(d("1200"), PayLinksLogic.settleAmount("0.4", d("1200"), Currency.JPY)) // rounds to 0 -> full debt
        assertEquals(d("1200"), PayLinksLogic.settleAmount("1200.5", d("1200"), Currency.TWD)) // 1201 > 1200
        assertEquals(d("1200"), PayLinksLogic.settleAmount("1200", d("1200"), Currency.TWD))
        assertEquals(d("99"), PayLinksLogic.settleAmount("99,4", d("1200"), Currency.TWD))
    }

    @Test fun settleAmountIsNeverDoubleBased() {
        // 0.1 + 0.2 style values that a Double would break
        assertEquals(d("0.30"), PayLinksLogic.settleAmount("0.30", d("0.30"), Currency.USD))
        assertEquals(d("123456789012.34"), PayLinksLogic.settleAmount("123456789012.34", d("123456789012.34"), Currency.EUR))
    }

    // ---- links: 5 currencies x 3 kinds x 2 contexts (rules 11-13)

    @Test fun everyCurrencyKindAndContextBuildsTheSpecifiedLink() {
        val amount = d("1234.5")
        val group = "Trip & Co #1?"
        val note = "Xpenzes%3A%20Trip%20%26%20Co%20%231%3F"
        Currency.entries.forEach { cur ->
            val a = amount.setScale(cur.decimals, java.math.RoundingMode.HALF_UP).toPlainString()
            PayKind.entries.forEach { kind ->
                val settle = PayLinksLogic.buildPayLink(kind, "Handle1", amount, cur, group, LinkContext.Settle)
                val card = PayLinksLogic.buildPayLink(kind, "Handle1", amount, cur, group, LinkContext.Card)
                val label = "${kind.code} ${cur.code}"
                assertFalse(label, card.amountPrefilled); assertEquals(label, null, card.amountNote)
                assertFalse(label, card.url.contains("amount") || card.url.contains("note") || card.url.contains('?') && kind != PayKind.Venmo)
                assertTrue(label, settle.url.startsWith("https://") && card.url.startsWith("https://"))
                assertFalse(label, settle.url.contains('+') || settle.url.contains(' ') || settle.url.contains("%2B"))
                assertEquals("$label card", when (kind) { PayKind.Venmo -> "https://venmo.com/Handle1"; PayKind.CashApp -> "https://cash.app/\$Handle1"; PayKind.PayPal -> "https://paypal.me/Handle1" }, card.url)
                when (kind) {
                    PayKind.Venmo -> if (cur == Currency.USD) {
                        assertEquals(label, "https://venmo.com/Handle1?txn=pay&amount=$a&note=$note", settle.url); assertTrue(settle.amountPrefilled); assertEquals(null, settle.amountNote)
                    } else {
                        assertEquals(label, "https://venmo.com/Handle1?txn=pay&note=$note", settle.url); assertFalse(settle.amountPrefilled); assertEquals(AmountNote.UsdOnly, settle.amountNote)
                    }
                    PayKind.CashApp -> { assertEquals(label, "https://cash.app/\$Handle1", settle.url); assertFalse(settle.amountPrefilled); assertEquals(AmountNote.NotSupported, settle.amountNote) }
                    PayKind.PayPal -> { assertEquals(label, "https://paypal.me/Handle1/$a${cur.code}", settle.url); assertTrue(settle.amountPrefilled); assertEquals(null, settle.amountNote) }
                }
            }
        }
    }

    @Test fun formatAmountIsPlainHalfUpWithNoGroupingOrExponent() {
        assertEquals("1201", PayLinksLogic.formatAmount(d("1200.5"), Currency.JPY))
        assertEquals("1200", PayLinksLogic.formatAmount(d("1200.49"), Currency.TWD))
        assertEquals("12.50", PayLinksLogic.formatAmount(d("12.5"), Currency.USD))
        assertEquals("0.01", PayLinksLogic.formatAmount(d("0.005"), Currency.GBP))
        assertEquals("0.00", PayLinksLogic.formatAmount(d("0.004"), Currency.EUR))
        assertEquals("1000000000.00", PayLinksLogic.formatAmount(d("1E+9"), Currency.USD)) // no exponent notation
        assertEquals("1234567.89", PayLinksLogic.formatAmount(d("1234567.894"), Currency.USD))
        assertEquals("0", PayLinksLogic.formatAmount(d("0.4"), Currency.JPY))
    }

    @Test fun amountNoteShowsTheUsedAmountWithSymbolAndNoGrouping() {
        assertEquals("Venmo only takes USD: enter ¥1200 yourself", PayLinksLogic.amountNoteText(AmountNote.UsdOnly, com.hoshizora.xpenzes.core.money.Money.format(d("1200"), Currency.JPY)))
        assertEquals("Cash App can't take an amount from a link: enter NT\$1234567 yourself",
            PayLinksLogic.amountNoteText(AmountNote.NotSupported, com.hoshizora.xpenzes.core.money.Money.format(d("1234567"), Currency.TWD)))
    }

    // ---- ordering helpers (rule 5)

    @Test fun reorderWritesOnlyWhenTheValueChangesAndRenumbersFromZero() {
        val before = listOf(PayMethod(PayKind.Venmo, "v", 3), PayMethod(PayKind.CashApp, "c", 3), PayMethod(PayKind.PayPal, "p", 9))
        val after = listOf(before[1], before[0], before[2])
        val writes = PayLinksLogic.reorderWrites(before, after)
        assertEquals(setOf(PayKind.CashApp to 0, PayKind.Venmo to 1, PayKind.PayPal to 2), writes.map { it.kind to it.sortOrder }.toSet())
        assertTrue(PayLinksLogic.reorderWrites(emptyList(), emptyList()).isEmpty())
        val same = listOf(PayMethod(PayKind.Venmo, "v", 0), PayMethod(PayKind.CashApp, "c", 1))
        assertTrue(PayLinksLogic.reorderWrites(same, same).isEmpty())
    }

    @Test fun sortedIsStableForEqualOrderAndUsesKindCodeNotEnumOrder() {
        val l = listOf(PayMethod(PayKind.Venmo, "v", 0), PayMethod(PayKind.PayPal, "p", 0), PayMethod(PayKind.CashApp, "c", 0))
        assertEquals(listOf(PayKind.CashApp, PayKind.PayPal, PayKind.Venmo), PayLinksLogic.sorted(l).map { it.kind })
    }

    // ---- hard rule: no floating point money in the feature

    @Test fun noFloatingPointInThePayLinksSources() {
        val dir = listOf("src/main/java/com/hoshizora/xpenzes/feature/paylinks", "app/src/main/java/com/hoshizora/xpenzes/feature/paylinks").map(::File).first { it.isDirectory }
        val bad = Regex("\\b(Double|Float|toDouble|toFloat|toDoubleOrNull|NumberFormat|DecimalFormat|URLEncoder)\\b")
        dir.listFiles { f -> f.extension == "kt" }!!.forEach { f ->
            f.readLines().forEachIndexed { n, line ->
                val trimmed = line.trim()
                if (trimmed.startsWith("*") || trimmed.startsWith("/**") || trimmed.startsWith("//")) return@forEachIndexed // comments may say what is NOT used
                val code = line.substringBefore("//")
                assertFalse("${f.name}:${n + 1} uses ${bad.find(code)?.value}", bad.containsMatchIn(code.replace(Regex("\"[^\"]*\""), "\"\"")))
            }
        }
    }
}
