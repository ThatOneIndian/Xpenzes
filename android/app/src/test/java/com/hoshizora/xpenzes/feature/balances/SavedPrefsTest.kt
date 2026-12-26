package com.hoshizora.xpenzes.feature.balances

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.RatesToUsd
import com.hoshizora.xpenzes.feature.groupdetail.ExpenseShare
import com.hoshizora.xpenzes.feature.groupdetail.GroupDetailApi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.math.BigDecimal

/** specs/balances.md rule 7: the remembered home currency and rates. */
class SavedPrefsTest {
    private val rates = RatesToUsd.FALLBACK.with(Currency.JPY, BigDecimal("0.00641234567890123456789"))

    @Test fun comesBackExactlyForTheSameAccount() {
        val saved = SavedPrefs.decode(SavedPrefs.of("alex", Currency.JPY, rates).encode(), "alex")!!
        assertEquals("JPY", saved.currency)
        assertEquals(BigDecimal("0.00641234567890123456789"), saved.ratesToUsd().rate(Currency.JPY))
        assertEquals(BigDecimal("1.08"), saved.ratesToUsd().rate(Currency.EUR))
    }

    @Test fun anotherAccountNeverGetsIt() = assertNull(SavedPrefs.decode(SavedPrefs.of("alex", Currency.JPY, rates).encode(), "blair"))

    @Test fun missingOrUnreadableDataIsIgnored() {
        assertNull(SavedPrefs.decode(null, "alex"))
        assertNull(SavedPrefs.decode("nonsense", "alex"))
    }
}

/** specs/group-detail.md rule 0: an expense brings its splits. */
class ExpenseSharesTest {
    @Test fun readsSplitsWithExactAmounts() {
        val rows = listOf(GroupDetailApi.ShareRow("alex", "0.10"), GroupDetailApi.ShareRow(null, "0.20"), GroupDetailApi.ShareRow("blair", null))
        assertEquals(listOf(ExpenseShare(7, "alex", BigDecimal("0.10"))), GroupDetailApi.shares(7, rows))
        assertEquals(emptyList<ExpenseShare>(), GroupDetailApi.shares(7, null))
    }
}
