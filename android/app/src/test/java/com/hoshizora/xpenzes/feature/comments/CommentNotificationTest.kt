package com.hoshizora.xpenzes.feature.comments

import com.hoshizora.xpenzes.feature.notifications.CommentNotification
import com.hoshizora.xpenzes.feature.notifications.NotificationsApi
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.Instant

class CommentNotificationTest {
    private fun params(sender: String? = "Alex Kim", description: String? = "Dinner", preview: String? = "I only had the salad", dropSender: Boolean = false) =
        buildJsonObject {
            if (!dropSender) put("sender", sender)
            if (description != null) put("description", description)
            if (preview != null) put("preview", preview)
            put("comment_id", 5)
        }

    private fun item(kind: String?, p: JsonObject?) = NotificationsApi.Item(1, "comment", "English fallback", Instant.EPOCH, false, kind, p)

    @Test fun rendersCommentFromParams() {
        val i = item("comment", params())
        assertEquals("New Comment", i.title)
        assertEquals("Alex commented on \"Dinner\": I only had the salad", i.text)
    }

    @Test fun nullSenderIsSomeone() {
        assertEquals("Someone commented on \"Dinner\": hi", item("comment", params(sender = null, preview = "hi")).text)
        assertEquals("Someone commented on \"Dinner\": hi", item("comment", params(sender = "  ", preview = "hi")).text)
    }

    @Test fun deletedUserSender() {
        assertEquals("Deleted user commented on \"Dinner\": hi", item("comment", params(sender = "Deleted user", preview = "hi")).text)
    }

    @Test fun userTextIsDataNotFormat() {
        val i = item("comment", params(description = "%s %1\$s {1} 100%", preview = "%d \\ \" {3}"))
        assertEquals("Alex commented on \"%s %1\$s {1} 100%\": %d \\ \" {3}", i.text)
    }

    @Test fun fallsBackToMessage() {
        assertNull(CommentNotification.render("other", params()))
        assertNull(CommentNotification.render(null, params()))
        assertNull(CommentNotification.render("comment", null))
        assertNull(CommentNotification.render("comment", params(description = null)))
        assertNull(CommentNotification.render("comment", params(preview = null)))
        assertNull(CommentNotification.render("comment", params(dropSender = true)))
        val unknown = item("reaction", params())
        assertEquals("English fallback", unknown.text)
        assertEquals("Update", unknown.title)
        assertEquals("English fallback", item("comment", null).text)
    }

    @Test fun oldRowsKeepTheirTitles() {
        assertEquals("New Expense", NotificationsApi.Item(1, "expense", "m", Instant.EPOCH, false).title)
        assertEquals("m", NotificationsApi.Item(1, "expense", "m", Instant.EPOCH, false).text)
    }

    @Test fun decodesRealisticNotificationRowParams() {
        val json = """{"sender":"Alex Kim","sender_id":"u1","expense_id":12,"comment_id":34,"description":"Dinner","group_id":"g","group_name":"Trip","preview":"hello\u2026"}"""
        val obj = Json.parseToJsonElement(json) as JsonObject
        assertEquals("Alex commented on \"Dinner\": hello\u2026", CommentNotification.render("comment", obj).let { it })
        val nullSender = Json.parseToJsonElement("""{"sender":null,"description":"D","preview":"p"}""") as JsonObject
        assertEquals("Someone commented on \"D\": p", CommentNotification.render("comment", nullSender))
    }
}
