package com.hoshizora.xpenzes.feature.paylinks

import com.hoshizora.xpenzes.core.money.Currency
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal

/** Edges the fixture does not pin by itself (specs/pay-links.md rules 10, 14, 15). */
class PayLinksLogicTest {
    private val d = { s: String -> BigDecimal(s) }

    @Test fun noteNeverSplitsASurrogatePair() {
        // "Xpenzes: " is 9 code points; 91 emoji (2 UTF-16 units each) put the 100th code point at the very end.
        val name = "😀".repeat(120)
        val note = PayLinksLogic.noteText(name)
        assertEquals(100, note.codePointCount(0, note.length))
        assertEquals(9 + 91 * 2, note.length)
        assertFalse(Character.isHighSurrogate(note.last()))
        assertEquals(note.toByteArray(Charsets.UTF_8).toString(Charsets.UTF_8), note) // valid UTF-8 round trip
    }

    @Test fun percentEncodeNeverWritesPlus() {
        assertEquals("a%20b%2Bc", PayLinksLogic.percentEncode("a b+c"))
        assertEquals("%E3%81%82", PayLinksLogic.percentEncode("あ"))
        assertEquals("A-z_0.9~", PayLinksLogic.percentEncode("A-z_0.9~"))
    }

    @Test fun settleAmountUsesTypedAmountOnlyWhenValidAndNotOverTheDebt() {
        val debt = d("30.00")
        assertEquals(d("12.50"), PayLinksLogic.settleAmount("12.5", debt, Currency.USD))
        assertEquals(d("30.00"), PayLinksLogic.settleAmount("30", debt, Currency.USD))
        assertEquals("over the debt -> full debt", debt, PayLinksLogic.settleAmount("40", debt, Currency.USD))
        assertEquals("one minor unit over is NOT allowed here", debt, PayLinksLogic.settleAmount("30.01", debt, Currency.USD))
        assertEquals("zero", debt, PayLinksLogic.settleAmount("0", debt, Currency.USD))
        assertEquals("negative", debt, PayLinksLogic.settleAmount("-5", debt, Currency.USD))
        assertEquals("garbage", debt, PayLinksLogic.settleAmount("abc", debt, Currency.USD))
        assertEquals("empty", debt, PayLinksLogic.settleAmount("", debt, Currency.USD))
        assertEquals("comma decimal", d("7.50"), PayLinksLogic.settleAmount("7,5", debt, Currency.USD))
        assertEquals(d("500"), PayLinksLogic.settleAmount("500", d("1200"), Currency.JPY))
        assertEquals("rounds to the currency before comparing", d("1200"), PayLinksLogic.settleAmount("1200.4", d("1200"), Currency.JPY))
    }

    @Test fun debtorOnlyAndCardButtonVisibility() {
        assertTrue(PayLinksLogic.showsPaySection("b", "b"))
        assertFalse("creditor", PayLinksLogic.showsPaySection("b", "a"))
        assertFalse("signed out", PayLinksLogic.showsPaySection("b", null))
        assertTrue(PayLinksLogic.showsCardButton("a", "Alice Li", "b"))
        assertFalse("myself", PayLinksLogic.showsCardButton("b", "Bob", "b"))
        assertFalse("deleted user", PayLinksLogic.showsCardButton("c", "Deleted user", "b"))
    }

    @Test fun sortedBySortOrderThenKind() {
        val list = listOf(PayMethod(PayKind.Venmo, "v", 1), PayMethod(PayKind.PayPal, "p", 1), PayMethod(PayKind.CashApp, "c", 0))
        assertEquals(listOf(PayKind.CashApp, PayKind.PayPal, PayKind.Venmo), PayLinksLogic.sorted(list).map { it.kind })
    }

    @Test fun errorMessagesFollowTheSpec() {
        assertEquals("Must be at least 5 characters.", HandleError.TooShort.message(PayKind.Venmo))
        assertEquals("Can be at most 30 characters.", HandleError.TooLong.message(PayKind.Venmo))
        assertEquals("Can be at most 20 characters.", HandleError.TooLong.message(PayKind.PayPal))
        assertEquals("Use only letters, numbers, - and _.", HandleError.InvalidCharacters.message(PayKind.Venmo))
        assertEquals("Use only letters and numbers.", HandleError.InvalidCharacters.message(PayKind.PayPal))
        assertEquals("Must include at least one letter.", HandleError.NeedsLetter.message(PayKind.CashApp))
        assertEquals("Enter a username.", HandleError.Empty.message(PayKind.CashApp))
        assertEquals("Venmo only takes USD: enter ¥1200 yourself", PayLinksLogic.amountNoteText(AmountNote.UsdOnly, "¥1200"))
        assertEquals("Cash App can't take an amount from a link: enter \$30.00 yourself", PayLinksLogic.amountNoteText(AmountNote.NotSupported, "\$30.00"))
    }
}
