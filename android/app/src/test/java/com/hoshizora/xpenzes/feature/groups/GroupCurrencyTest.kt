package com.hoshizora.xpenzes.feature.groups

import com.hoshizora.xpenzes.core.money.Currency
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** specs/group-currency.md */
class GroupCurrencyTest {
    @Test fun newExpenseStartsInTheGroupDefault() {
        assertEquals(Currency.JPY, GroupCurrency.starting(null, Currency.JPY))
        assertEquals(Currency.TWD, GroupCurrency.starting(null, Currency.TWD))
    }

    @Test fun draftWins() {
        assertEquals(Currency.EUR, GroupCurrency.starting("EUR", Currency.GBP))
        // Drafts saved before this feature say USD; they still win.
        assertEquals(Currency.USD, GroupCurrency.starting("USD", Currency.JPY))
    }

    @Test fun emptyDraftDoesNotHoldTheCurrency() {
        assertNull(GroupCurrency.draftCurrency("", " ", "EUR"))
        assertEquals("EUR", GroupCurrency.draftCurrency("Taxi", "", "EUR"))
        assertEquals("EUR", GroupCurrency.draftCurrency("", "12", "EUR"))
    }

    @Test fun usdWhenNothingIsKnown() = assertEquals(Currency.USD, GroupCurrency.starting(null, null))

    @Test fun parse() {
        assertEquals(Currency.JPY, GroupCurrency.parse("JPY"))
        assertEquals(Currency.TWD, GroupCurrency.parse("twd"))
        assertNull(GroupCurrency.parse("CAD"))
        assertNull(GroupCurrency.parse(null))
        assertNull(GroupCurrency.parse(""))
    }

    @Test fun createStartsAtHomeUntilPicked() {
        assertEquals(Currency.GBP, CreateGroupUiState().currencyOrHome(Currency.GBP))
        assertEquals(Currency.JPY, CreateGroupUiState(currency = Currency.JPY).currencyOrHome(Currency.GBP))
    }
}
