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

    // Rule 7: "Clear all".
    private fun item(id: Long) = NotificationsApi.Item(id, "expense", "", Instant.ofEpochSecond(id), true)
    private val inbox = NotificationsApi.Inbox(
        requests = listOf(NotificationsApi.FriendRequest(1, "u", "Blair", null)),
        invites = listOf(NotificationsApi.GroupInvite(2, "Trip")),
        items = listOf(item(12), item(11), item(10)),
    )

    @Test fun clearAllRemovesRowsAndKeepsRequestsAndInvites() {
        assertEquals(inbox.copy(items = emptyList()), inbox.clearing(12))
    }

    @Test fun clearAllKeepsRowThatArrivedAfterTheTap() {
        assertEquals(listOf(12L), inbox.clearing(11).items.map { it.id })
    }

    @Test fun failedClearRestoresRowsOnceNewestFirst() {
        val after = inbox.clearing(12).copy(items = listOf(item(13), item(12))) // 12 is back from a reload
        assertEquals(listOf(13L, 12L, 11L, 10L), after.restoring(inbox.items).items.map { it.id })
    }
}
