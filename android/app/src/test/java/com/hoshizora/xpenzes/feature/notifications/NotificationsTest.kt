package com.hoshizora.xpenzes.feature.notifications

import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.Instant

class NotificationsTest {
    @Test fun titlesFollowLegacy() {
        fun t(type: String) = NotificationsApi.Item(1, type, "", Instant.EPOCH, false).title
        assertEquals("New Expense", t("expense"))
        assertEquals("Payment Received", t("settlement"))
        assertEquals("Payment Reminder", t("reminder"))
        assertEquals("Update", t("other"))
    }
}
