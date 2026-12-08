package com.hoshizora.xpenzes.feature.chat

import com.hoshizora.xpenzes.core.text.UserText.Result
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.mockk.every
import io.mockk.mockk
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.JsonNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime

internal fun msg(id: Long, author: String = "a", at: Instant = Instant.EPOCH.plusSeconds(id), body: String = "m$id", deleted: Boolean = false, edited: Boolean = false) =
    ChatMessage(id, "g", author, if (deleted) "" else body, at, if (edited) at.plusSeconds(1) else null, if (deleted) at.plusSeconds(2) else null)

class ChatValidationTest {
    private fun v(s: String) = ChatValidation.validate(s)

    @Test fun emptyAndWhitespaceOnly() {
        assertEquals(Result.Empty, v(""))
        assertEquals(Result.Empty, v("   \n\t "))
        assertEquals(Result.Empty, v("\u3000\u3000"))
        assertEquals(Result.Empty, v("\u200B\u200C\u200D\u2060\uFEFF"))
        assertEquals(Result.Empty, v(" \u200B\n\u3000\uFEFF\u0085\t\u2003"))
    }

    @Test fun boundaries() {
        assertEquals(Result.Valid("a"), v("a"))
        assertEquals(Result.Valid("a".repeat(2000)), v("a".repeat(2000)))
        assertEquals(Result.TooLong, v("a".repeat(2001)))
        // Trailing blanks beyond the limit are trimmed first; inner ones are kept.
        assertEquals(Result.Valid("a".repeat(2000)), v("\u3000" + "a".repeat(2000) + " \n\u200B"))
        assertEquals(Result.Valid("a \n b"), v("  a \n b  "))
    }

    @Test fun countsCodePointsNotUtf16Units() {
        val emoji = "\uD83D\uDE00" // one code point, two chars
        assertEquals(Result.Valid(emoji.repeat(2000)), v(emoji.repeat(2000)))
        assertEquals(Result.TooLong, v(emoji.repeat(2001)))
        val body = "a".repeat(1999) + emoji // 2000 code points, 2001 chars
        assertEquals(2001, body.length)
        assertEquals(Result.Valid(body), v(body))
        assertEquals(Result.TooLong, v(body + "a"))
        // A lone surrogate is one code point and is not trimmed.
        assertEquals(Result.Valid("\uD83D"), v(" \uD83D "))
    }

    @Test fun usesTheSameTrimSetAsComments() {
        assertEquals(com.hoshizora.xpenzes.feature.comments.CommentValidation.TRIM_SET, com.hoshizora.xpenzes.core.text.UserText.TRIM_SET)
        // U+001C is not in the set: Kotlin's trim() would strip it, ours keeps it.
        assertEquals(Result.Valid("\u001Chi"), v(" \u001Chi "))
    }
}

class ChatMergeTest {
    @Test fun reversesAServerPageForDisplay() {
        val page = listOf(msg(5), msg(4), msg(3)) // newest first, like the RPC
        assertEquals(listOf(3L, 4L, 5L), ChatMerge.mergePage(emptyList(), page).map { it.id })
    }

    @Test fun prependsOlderPageAndKeepsOrder() {
        val shown = listOf(msg(4), msg(5))
        val merged = ChatMerge.mergePage(shown, listOf(msg(3), msg(2), msg(1)))
        assertEquals(listOf(1L, 2L, 3L, 4L, 5L), merged.map { it.id })
        assertEquals(1L, ChatMerge.cursor(merged))
    }

    @Test fun dedupesById_keepingTheRowAlreadyShown() {
        val live = msg(5, body = "edited live", edited = true)
        val merged = ChatMerge.mergePage(listOf(live), listOf(msg(5, body = "old"), msg(4)))
        assertEquals(listOf(4L, 5L), merged.map { it.id })
        assertEquals("edited live", merged.last().body)
    }

    @Test fun ordersByCreatedAtThenId() {
        val t = Instant.EPOCH.plusSeconds(100)
        val merged = ChatMerge.mergePage(emptyList(), listOf(msg(9, at = t), msg(7, at = t), msg(8, at = t.minusSeconds(5))))
        assertEquals(listOf(8L, 7L, 9L), merged.map { it.id })
    }

    @Test fun upsertReplacesOrInsertsInOrder() {
        val list = listOf(msg(1), msg(3))
        assertEquals(listOf(1L, 2L, 3L), ChatMerge.upsert(list, msg(2)).map { it.id })
        val edited = ChatMerge.upsert(list, msg(3, body = "x", edited = true))
        assertEquals(listOf(1L, 3L), edited.map { it.id })
        assertEquals("x", edited.last().body)
        // A soft delete arrives as an update of the same id.
        assertTrue(ChatMerge.upsert(list, msg(1, deleted = true)).first().isDeleted)
    }

    @Test fun cursorOfEmptyListIsNull() = assertNull(ChatMerge.cursor(emptyList()))
}

class ChatDisplayTest {
    private val tokyo = ZoneId.of("Asia/Tokyo")
    private val la = ZoneId.of("America/Los_Angeles")
    private fun at(zone: ZoneId, y: Int, mo: Int, d: Int, h: Int, mi: Int = 0) = ZonedDateTime.of(y, mo, d, h, mi, 0, 0, zone).toInstant()

    @Test fun separatorIdsUseTheLocalDate() {
        // 2026-12-08 23:30 in Los Angeles is already 12-09 16:30 in Tokyo.
        val m = msg(1, at = at(la, 2026, 12, 8, 23, 30))
        assertEquals("chat_day_separator_2026-12-08", (ChatDisplay.build(listOf(m), emptyList(), "me", la).first() as ChatItem.Day).testTag)
        assertEquals("chat_day_separator_2026-12-09", (ChatDisplay.build(listOf(m), emptyList(), "me", tokyo).first() as ChatItem.Day).testTag)
    }

    @Test fun oneSeparatorPerDayBeforeItsFirstMessage() {
        val items = ChatDisplay.build(
            listOf(msg(1, at = at(tokyo, 2026, 12, 7, 9)), msg(2, at = at(tokyo, 2026, 12, 7, 23, 59)), msg(3, at = at(tokyo, 2026, 12, 8, 0, 1))),
            emptyList(), "me", tokyo,
        )
        assertEquals(listOf("d_2026-12-07", "m_1", "m_2", "d_2026-12-08", "m_3"), items.map { it.key })
    }

    @Test fun labelsTodayYesterdayAndOlder() {
        val today = LocalDate.of(2026, 12, 8)
        assertEquals("Today", ChatDisplay.dayLabel(today, today))
        assertEquals("Yesterday", ChatDisplay.dayLabel(today.minusDays(1), today))
        // Older: the medium date (JVM tests have no Android pattern generator, so the locale's medium style).
        assertTrue(ChatDisplay.dayLabel(today.minusDays(2), today).contains("2026"))
        assertEquals("Today", ChatDisplay.dayLabel(LocalDate.now()))
    }

    @Test fun nameOnTheFirstMessageOfARunOnly() {
        val d = at(tokyo, 2026, 12, 8, 10)
        val items = ChatDisplay.build(
            listOf(
                msg(1, "bob", d), msg(2, "bob", d.plusSeconds(5)), msg(3, "me", d.plusSeconds(10)), msg(4, "bob", d.plusSeconds(15)),
                msg(5, "bob", at(tokyo, 2026, 12, 9, 10)), // next day: a new run
            ),
            emptyList(), "me", tokyo,
        ).filterIsInstance<ChatItem.Message>()
        assertEquals(listOf(true, false, false, true, true), items.map { it.showName })
        assertEquals(listOf(false, false, true, false, false), items.map { it.mine })
    }

    @Test fun pendingRowsSitAtTheBottomWithLocalIds() {
        val items = ChatDisplay.build(listOf(msg(1)), listOf(PendingMessage("abc", "hi", PendingStatus.Failed)), "me", ZoneId.of("UTC"))
        val local = items.last() as ChatItem.Local
        assertEquals("chat_message_row_local_abc", local.testTag)
        assertEquals("chat_message_row_1", (items[1] as ChatItem.Message).testTag)
    }
}

class ChatBadgeTest {
    @Test fun text() {
        assertNull(ChatBadge.text(0))
        assertNull(ChatBadge.text(-3))
        assertEquals("1", ChatBadge.text(1))
        assertEquals("99", ChatBadge.text(99))
        assertEquals("99+", ChatBadge.text(100))
        assertEquals("99+", ChatBadge.text(250))
    }
}

class ChatErrorsTest {
    @Test fun onlyGc429IsTheRateLimit() {
        assertTrue(ChatErrors.isRateLimit("GC429"))
        assertFalse(ChatErrors.isRateLimit("42501"))
        assertFalse(ChatErrors.isRateLimit("23514"))
        assertFalse(ChatErrors.isRateLimit(null))
        assertFalse(ChatErrors.isRateLimit("gc429"))
    }

    @Test fun mapsThePostgrestErrorCode() {
        val limited = mockk<PostgrestRestException> { every { code } returns "GC429" }
        val other = mockk<PostgrestRestException> { every { code } returns "42501" }
        assertTrue(ChatErrors.isRateLimit(limited as Throwable))
        assertFalse(ChatErrors.isRateLimit(other as Throwable))
        assertFalse(ChatErrors.isRateLimit(RuntimeException("GC429")))
    }
}

class ChatTimeAndRecordTest {
    @Test fun parsesPostgrestAndRealtimeTimestamps() {
        val expected = Instant.parse("2026-12-08T10:00:00.123456Z")
        assertEquals(expected, ChatTime.parse("2026-12-08T10:00:00.123456+00:00"))
        assertEquals(expected, ChatTime.parse("2026-12-08T10:00:00.123456Z"))
        assertEquals(expected, ChatTime.parse("2026-12-08 10:00:00.123456+00"))
        assertEquals(expected, ChatTime.parse("2026-12-08T10:00:00.123456"))
        assertEquals(Instant.parse("2026-12-08T01:00:00Z"), ChatTime.parse("2026-12-08T10:00:00+09:00"))
    }

    @Test fun readsARealtimeRecord() {
        val record = buildJsonObject {
            put("id", 42); put("group_id", "g1"); put("author_id", "u1"); put("body", "hi")
            put("created_at", "2026-12-08T10:00:00.5+00:00"); put("edited_at", JsonNull); put("deleted_at", "2026-12-08T11:00:00+00:00")
        }
        val m = RealtimeRecords.message(record)!!
        assertEquals(42L, m.id); assertEquals("g1", m.groupId); assertEquals("u1", m.authorId)
        assertNull(m.editedAt); assertTrue(m.isDeleted)
        assertNull(RealtimeRecords.message(buildJsonObject { put("id", 1) }))
    }
}

class AuthorNameTest {
    @Test fun rule16() {
        assertEquals("Alex", AuthorName("Alex Kim").firstName())
        assertEquals("Deleted user", AuthorName("Deleted user").firstName())
        assertEquals("Deleted user", AuthorName(null, missing = true).firstName())
        assertEquals("Unknown member", AuthorName("   ").firstName())
        assertEquals("Unknown member", AuthorName(null).firstName())
        // Only the exact name maps; anything else is a first word.
        assertEquals("Deleted", AuthorName("Deleted users").firstName())
    }
}
