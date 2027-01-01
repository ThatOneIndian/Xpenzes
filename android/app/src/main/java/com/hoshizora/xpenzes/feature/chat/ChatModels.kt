package com.hoshizora.xpenzes.feature.chat

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.l10n.dateFormatter
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.text.UserText
import com.hoshizora.xpenzes.feature.comments.DELETED_USER_NAME
import java.time.Instant
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/** One `group_messages` row (specs/group-chat.md). A deleted message has an empty body and [deletedAt] set. */
data class ChatMessage(
    val id: Long,
    val groupId: String,
    val authorId: String,
    val body: String,
    val createdAt: Instant,
    val editedAt: Instant?,
    val deletedAt: Instant?,
    /** Mentioned user ids (specs/reactions-mentions.md M1). */
    val mentions: List<String> = emptyList(),
    /** The photo (specs/chat-photos.md); null without one and once deleted. */
    val photo: ChatPhotoRef? = null,
) {
    val isDeleted: Boolean get() = deletedAt != null
}

/** What is known about an author's profile; rule 16 turns it into the name shown. */
data class AuthorName(val fullName: String?, val missing: Boolean = false) {
    /** First word of the name; "Deleted user" / a missing profile -> localized; other blank -> "Unknown member". */
    fun firstName(): String {
        if (missing || fullName == DELETED_USER_NAME) return str(R.string.deleted_user)
        val first = fullName?.trim()?.split(Regex("\\s+"))?.firstOrNull()?.takeIf { it.isNotEmpty() }
        return first ?: str(R.string.unknown_member)
    }
}

enum class PendingStatus { Sending, Failed }

/** An own message that is not on the server yet; memory only (rule 3). */
data class PendingMessage(
    val localId: String,
    val body: String,
    val status: PendingStatus,
    /** False after GC429: no automatic retry (rule 4). */
    val autoRetry: Boolean = true,
    /** Mentioned users, sent with the message (M3). */
    val mentions: List<String> = emptyList(),
    val photo: ChatPhotoDraft? = null,
    /** Where the photo was uploaded; a retry after a failed insert reuses the file (chat-photos rule 5). */
    val uploadedPath: String? = null,
)

/** Validation for a chat body (rule 2): the shared trim, 1..2000 code points. */
object ChatValidation {
    const val MAX_LENGTH = 2000
    fun validate(text: String): UserText.Result = UserText.validate(text, MAX_LENGTH)
}

object ChatErrors {
    const val RATE_LIMIT_CODE = "GC429"

    /** Rule 4. */
    fun isRateLimit(code: String?): Boolean = code == RATE_LIMIT_CODE

    fun isRateLimit(e: Throwable): Boolean =
        e is io.github.jan.supabase.postgrest.exception.PostgrestRestException && isRateLimit(e.code)

    /**
     * The chat calls answer 42501 "You can only ..." to a signed-in user who isn't an accepted member,
     * also when the group no longer exists (rule 20). Other 42501s (a lost session) say something else.
     */
    fun isNoAccess(code: String?, message: String?): Boolean = code == "42501" && message?.startsWith("You can only") == true

    fun isNoAccess(e: Throwable): Boolean =
        e is io.github.jan.supabase.postgrest.exception.PostgrestRestException && isNoAccess(e.code, e.error)
}

/** Page, edit and realtime merging (rules 7, 8). Lists are oldest first. */
object ChatMerge {
    const val PAGE_SIZE = 50

    private val order = compareBy<ChatMessage>({ it.createdAt }, { it.id })

    /**
     * Insert or replace by id, keeping (created_at, id) order. Events can arrive out of order (a
     * realtime UPDATE for an edit after the delete response): a deleted row never comes back to
     * life, and an older edit never replaces a newer one.
     */
    fun upsert(list: List<ChatMessage>, message: ChatMessage): List<ChatMessage> {
        val i = list.indexOfFirst { it.id == message.id }
        if (i >= 0) {
            val old = list[i]
            if (isStale(old, message)) return list
            return list.toMutableList().also { it[i] = message }
        }
        return (list + message).sortedWith(order)
    }

    private fun isStale(old: ChatMessage, new: ChatMessage): Boolean {
        if (old.isDeleted) return !new.isDeleted
        if (new.isDeleted) return false
        val o = old.editedAt ?: return false
        val n = new.editedAt ?: return true // an unedited row after an edited one is older news
        return n < o
    }

    /** A server page arrives newest first; reverse it for display and merge it, deduplicating by id. */
    fun mergePage(list: List<ChatMessage>, pageNewestFirst: List<ChatMessage>): List<ChatMessage> {
        val incoming = pageNewestFirst.reversed()
        val byId = LinkedHashMap<Long, ChatMessage>()
        list.forEach { byId[it.id] = it }
        // A page (or the echo of an edit) may be older than what realtime already delivered: keep the newer row.
        incoming.forEach { m -> if (m.id !in byId) byId[m.id] = m }
        return byId.values.sortedWith(order)
    }

    /**
     * The newest page after a break in realtime (the app was in the background, rule 8): adds what is
     * new and applies edits and deletes. Null when the page doesn't reach the messages already shown;
     * keeping those would leave a hole that scrolling up never fills.
     */
    fun catchUp(list: List<ChatMessage>, pageNewestFirst: List<ChatMessage>): List<ChatMessage>? {
        val connected = pageNewestFirst.size < PAGE_SIZE || pageNewestFirst.any { m -> list.any { it.id == m.id } }
        return if (connected) pageNewestFirst.reversed().fold(list, ::upsert) else null
    }

    /**
     * The first page, merged into what realtime delivered while it loaded. An edit to a message older than a full
     * page is dropped: keeping it would move the paging cursor past the messages in between.
     */
    fun firstPage(list: List<ChatMessage>, pageNewestFirst: List<ChatMessage>): List<ChatMessage> {
        val oldest = pageNewestFirst.lastOrNull()?.takeIf { pageNewestFirst.size >= PAGE_SIZE }
        return mergePage(if (oldest == null) list else list.filter { order.compare(it, oldest) >= 0 }, pageNewestFirst)
    }

    /** Before the oldest message shown, so it belongs to a page that isn't loaded yet. */
    fun isOlderThanShown(list: List<ChatMessage>, m: ChatMessage): Boolean = list.firstOrNull()?.let { order.compare(m, it) < 0 } ?: false

    /** The keyset cursor: the oldest message id shown. */
    fun cursor(list: List<ChatMessage>): Long? = list.firstOrNull()?.id
}

/** Something the list shows, in order (rules on day separators and runs). */
sealed interface ChatItem {
    val key: String

    data class Day(val date: LocalDate) : ChatItem {
        override val key get() = "d_$date"
        /** `chat_day_separator_<yyyy-mm-dd>`. */
        val testTag get() = "chat_day_separator_$date"
    }

    data class Message(val message: ChatMessage, val mine: Boolean, val showName: Boolean) : ChatItem {
        override val key get() = "m_${message.id}"
        val testTag get() = "chat_message_row_${message.id}"
    }

    data class Local(val pending: PendingMessage) : ChatItem {
        override val key get() = "l_${pending.localId}"
        val testTag get() = "chat_message_row_local_${pending.localId}"
    }
}

object ChatDisplay {
    fun build(messages: List<ChatMessage>, pending: List<PendingMessage>, me: String?, zone: ZoneId = ZoneId.systemDefault()): List<ChatItem> {
        val out = ArrayList<ChatItem>(messages.size + pending.size + 4)
        var day: LocalDate? = null
        var prev: ChatMessage? = null
        for (m in messages) {
            val d = m.createdAt.atZone(zone).toLocalDate()
            if (d != day) { out += ChatItem.Day(d); day = d; prev = null }
            val mine = m.authorId == me
            // First message of a run by the same author on the same day (a separator resets the run).
            out += ChatItem.Message(m, mine, showName = !mine && prev?.authorId != m.authorId)
            prev = m
        }
        pending.forEach { out += ChatItem.Local(it) }
        return out
    }

    /** "Today", "Yesterday", otherwise the localized medium date. */
    fun dayLabel(date: LocalDate, today: LocalDate = LocalDate.now()): String = when (date) {
        today -> str(R.string.today)
        today.minusDays(1) -> str(R.string.yesterday)
        else -> dateFormatter().format(date)
    }

    /** Local short time in the app language ("14:05" / "2:05 PM"). */
    fun time(at: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
        DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(AppStrings.locale).format(at.atZone(zone))
}

/** Unread badge text (rule 9): hidden at 0, the real count up to 99, "99+" above. */
object ChatBadge {
    fun text(count: Int): String? = when {
        count <= 0 -> null
        count > 99 -> "99+"
        else -> count.toString()
    }
}

/**
 * Parses timestamps from PostgREST ("2026-12-08T10:00:00.123456+00:00") and from realtime records,
 * which may carry Postgres' own text form ("2026-12-08 10:00:00.1+00").
 */
object ChatTime {
    fun parse(text: String): Instant {
        var s = text.trim().replace(' ', 'T')
        if (Regex("[+-]\\d\\d$").containsMatchIn(s)) s += ":00"
        if (!Regex("(Z|[+-]\\d\\d:\\d\\d)$").containsMatchIn(s)) s += "Z"
        return OffsetDateTime.parse(s).toInstant()
    }
}
