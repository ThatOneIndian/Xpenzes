package com.hoshizora.xpenzes.feature.chat

import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.Backend
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.filter.FilterOperator
import io.github.jan.supabase.realtime.PostgresAction
import io.github.jan.supabase.realtime.channel
import io.github.jan.supabase.realtime.postgresChangeFlow
import io.github.jan.supabase.realtime.realtime
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.JsonArray
import com.hoshizora.xpenzes.feature.mentions.Reaction
import com.hoshizora.xpenzes.feature.mentions.ReactionLogic

/** One row of `get_group_chat_unread()`. */
data class GroupUnread(val groupId: String, val unreadCount: Int, val muted: Boolean, val lastMessageAt: java.time.Instant?)

/** A message row plus the author name and reactions when the RPC returned them. */
data class ChatRow(val message: ChatMessage, val author: AuthorName?, val reactions: List<Reaction> = emptyList())

@Serializable
internal data class MessageDto(
    val id: Long,
    @SerialName("group_id") val groupId: String,
    @SerialName("author_id") val authorId: String,
    @SerialName("author_name") val authorName: String? = null,
    val body: String = "",
    @SerialName("created_at") val createdAt: String,
    @SerialName("edited_at") val editedAt: String? = null,
    @SerialName("deleted_at") val deletedAt: String? = null,
    val mentions: List<String>? = null,
    val reactions: List<Reaction>? = null,
) {
    fun toMessage() = ChatMessage(
        id, groupId, authorId, body, ChatTime.parse(createdAt),
        editedAt?.let(ChatTime::parse), deletedAt?.let(ChatTime::parse), mentions.orEmpty(),
    )
}

@Serializable
internal data class UnreadDto(
    @SerialName("group_id") val groupId: String,
    @SerialName("unread_count") val unreadCount: Int = 0,
    val muted: Boolean = false,
    @SerialName("last_message_at") val lastMessageAt: String? = null,
) {
    fun toUnread() = GroupUnread(groupId, unreadCount, muted, lastMessageAt?.let(ChatTime::parse))
}

@Serializable private data class NewMessage(@SerialName("group_id") val groupId: String, val body: String, val mentions: List<String>)
@Serializable private data class MessageChange(val body: String, val mentions: List<String>)
@Serializable private data class ProfileName(@SerialName("full_name") val fullName: String? = null)

interface ChatApi {
    /** Newest first; [beforeId] null = the newest page. */
    suspend fun page(groupId: String, beforeId: Long?, limit: Int = ChatMerge.PAGE_SIZE): List<ChatRow>
    suspend fun send(groupId: String, body: String): ChatMessage
    suspend fun edit(messageId: Long, body: String): ChatMessage
    suspend fun delete(messageId: Long): ChatMessage
    suspend fun unread(): List<GroupUnread>
    suspend fun markRead(groupId: String)
    suspend fun setMuted(groupId: String, muted: Boolean): Boolean
    suspend fun setOpen(groupId: String, open: Boolean)
    /** `profiles.full_name` for [userId]; null when there is no such profile row. */
    suspend fun authorName(userId: String): AuthorName

    /** With mentions (specs/reactions-mentions.md); fakes that don't care keep the two-argument calls. */
    suspend fun send(groupId: String, body: String, mentions: List<String>): ChatMessage = send(groupId, body)
    suspend fun edit(messageId: Long, body: String, mentions: List<String>): ChatMessage = edit(messageId, body)
}

/** specs/group-chat.md "Client calls", exactly. */
object SupabaseChatApi : ChatApi {
    private const val SELECT = "id, group_id, author_id, body, mentions, created_at, edited_at, deleted_at"
    private val pg get() = Backend.client.postgrest

    override suspend fun page(groupId: String, beforeId: Long?, limit: Int): List<ChatRow> =
        pg.rpc("get_group_messages", buildJsonObject {
            put("p_group_id", groupId)
            put("p_before_id", beforeId)
            put("p_limit", limit)
        }).decodeList<MessageDto>().map {
            ChatRow(it.toMessage(), AuthorName(it.authorName, missing = it.authorName == null), it.reactions.orEmpty())
        }

    override suspend fun send(groupId: String, body: String): ChatMessage = send(groupId, body, emptyList())

    override suspend fun edit(messageId: Long, body: String): ChatMessage = edit(messageId, body, emptyList())

    override suspend fun send(groupId: String, body: String, mentions: List<String>): ChatMessage =
        Backend.client.from("group_messages").insert(NewMessage(groupId, body, mentions)) { select(Columns.raw(SELECT)) }
            .decodeSingle<MessageDto>().toMessage()

    override suspend fun edit(messageId: Long, body: String, mentions: List<String>): ChatMessage =
        Backend.client.from("group_messages").update(MessageChange(body, mentions)) {
            select(Columns.raw(SELECT))
            filter { eq("id", messageId) }
        }.decodeSingle<MessageDto>().toMessage()

    override suspend fun delete(messageId: Long): ChatMessage =
        pg.rpc("delete_group_message", buildJsonObject { put("p_message_id", messageId) }).decodeSingle<MessageDto>().toMessage()

    override suspend fun unread(): List<GroupUnread> =
        pg.rpc("get_group_chat_unread").decodeList<UnreadDto>().map { it.toUnread() }

    override suspend fun markRead(groupId: String) {
        pg.rpc("mark_group_chat_read", buildJsonObject { put("p_group_id", groupId) })
    }

    override suspend fun setMuted(groupId: String, muted: Boolean): Boolean =
        pg.rpc("set_group_chat_muted", buildJsonObject { put("p_group_id", groupId); put("p_muted", muted) }).decodeAs<Boolean>()

    override suspend fun setOpen(groupId: String, open: Boolean) {
        pg.rpc("set_group_chat_open", buildJsonObject { put("p_group_id", groupId); put("p_open", open) })
    }

    override suspend fun authorName(userId: String): AuthorName {
        val rows = Backend.client.from("profiles").select(Columns.list("full_name")) { filter { eq("id", userId) } }
            .decodeList<ProfileName>()
        return rows.firstOrNull()?.let { AuthorName(it.fullName) } ?: AuthorName(null, missing = true)
    }
}

/** Realtime for the chat screen and for the badges; [start] returns a stop function. */
interface ChatLive {
    /** Inserts and updates of one group's messages (channel `group-chat-<groupId>`). */
    fun messages(scope: CoroutineScope, groupId: String, onMessage: (ChatMessage) -> Unit): () -> Unit

    /** Any insert or update on a message I can see (channel `group-chat-unread-<userId>`). */
    fun unreadChanges(scope: CoroutineScope, userId: String, onChange: () -> Unit): () -> Unit

    /** Reactions added / removed in the group (specs/reactions-mentions.md R5): (messageId, reaction, added). */
    fun reactions(scope: CoroutineScope, groupId: String, onReaction: (Long, Reaction, Boolean) -> Unit): () -> Unit = {}
}

object SupabaseChatLive : ChatLive {
    override fun messages(scope: CoroutineScope, groupId: String, onMessage: (ChatMessage) -> Unit): () -> Unit {
        // Unique per ViewModel: supabase-kt returns an existing channel with the same name, and
        // postgresChangeFlow after joining it throws (same trap as the group channel).
        val ch = Backend.client.channel("group-chat-$groupId-${java.util.UUID.randomUUID()}")
        ch.postgresChangeFlow<PostgresAction>(schema = "public") {
            table = "group_messages"
            filter("group_id", FilterOperator.EQ, groupId)
        }.onEach { action ->
            val record = when (action) {
                is PostgresAction.Insert -> action.record
                is PostgresAction.Update -> action.record
                else -> null
            } ?: return@onEach
            RealtimeRecords.message(record)?.let(onMessage)
        }.launchIn(scope)
        scope.launch { runCatching { ch.subscribe() } }
        // The ViewModel scope is cancelled by the time this runs; unsubscribe on the client's own scope.
        return { AppScope.launch { runCatching { Backend.client.realtime.removeChannel(ch) } } }
    }

    override fun reactions(scope: CoroutineScope, groupId: String, onReaction: (Long, Reaction, Boolean) -> Unit): () -> Unit {
        val ch = Backend.client.channel("group-chat-reactions-$groupId-${java.util.UUID.randomUUID()}")
        ch.postgresChangeFlow<PostgresAction.Insert>(schema = "public") {
            table = "group_message_reactions"
            filter("group_id", FilterOperator.EQ, groupId)
        }.onEach { a -> ReactionLogic.decode(a.record, "message_id")?.let { (id, r) -> onReaction(id, r, true) } }.launchIn(scope)
        // Deletes can't be filtered; the old record is the whole primary key (message_id, user_id, emoji).
        ch.postgresChangeFlow<PostgresAction.Delete>(schema = "public") { table = "group_message_reactions" }
            .onEach { a -> ReactionLogic.decode(a.oldRecord, "message_id")?.let { (id, r) -> onReaction(id, r, false) } }.launchIn(scope)
        scope.launch { runCatching { ch.subscribe() } }
        return { AppScope.launch { runCatching { Backend.client.realtime.removeChannel(ch) } } }
    }

    override fun unreadChanges(scope: CoroutineScope, userId: String, onChange: () -> Unit): () -> Unit {
        val ch = Backend.client.channel("group-chat-unread-$userId-${java.util.UUID.randomUUID()}")
        ch.postgresChangeFlow<PostgresAction>(schema = "public") { table = "group_messages" }
            .onEach { if (it is PostgresAction.Insert || it is PostgresAction.Update) onChange() }.launchIn(scope)
        scope.launch { runCatching { ch.subscribe() } }
        return { AppScope.launch { runCatching { Backend.client.realtime.removeChannel(ch) } } }
    }
}

/** Reads a realtime `record` (all values JSON; timestamps are text). */
internal object RealtimeRecords {
    fun message(record: JsonObject): ChatMessage? = runCatching {
        fun text(name: String): String? = (record[name] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.contentOrNull
        ChatMessage(
            id = record["id"]!!.jsonPrimitive.longOrNull ?: return null,
            groupId = text("group_id") ?: return null,
            authorId = text("author_id") ?: return null,
            body = text("body").orEmpty(),
            createdAt = ChatTime.parse(text("created_at") ?: return null),
            editedAt = text("edited_at")?.let(ChatTime::parse),
            deletedAt = text("deleted_at")?.let(ChatTime::parse),
            mentions = (record["mentions"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty(),
        )
    }.getOrNull()
}
