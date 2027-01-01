package com.hoshizora.xpenzes.feature.comments

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.onJoined
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.mentions.Reaction
import com.hoshizora.xpenzes.feature.mentions.ReactionLogic
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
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
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.time.Instant
import java.time.OffsetDateTime

/** Anonymized profiles (`delete_my_account`) keep this exact name. */
const val DELETED_USER_NAME = "Deleted user"

/** The whole name to show, with a deleted account's translated. */
fun memberDisplayName(fullName: String): String = if (fullName == DELETED_USER_NAME) str(R.string.deleted_user) else fullName

/** First word of the name; a deleted account reads the localized "Deleted user". Null when there is no name. */
fun memberFirstName(fullName: String?): String? =
    if (fullName == DELETED_USER_NAME) str(R.string.deleted_user)
    else fullName?.trim()?.takeIf { it.isNotEmpty() }?.split(" ")?.first()

data class ExpenseComment(
    val id: Long,
    val expenseId: Long,
    val authorId: String,
    /** `profiles.full_name`; null when the profile row is missing or has no name. */
    val authorFullName: String?,
    /** True when the embedded author is missing entirely. */
    val authorMissing: Boolean,
    val body: String,
    val createdAt: Instant,
    val editedAt: Instant?,
    /** Mentioned user ids (specs/reactions-mentions.md M1). */
    val mentions: List<String> = emptyList(),
    /** Everyone's reactions on this comment (R1-R2). */
    val reactions: List<Reaction> = emptyList(),
) {
    /** Rule 8. Built when shown, so it follows the app language. */
    val authorFirstName: String get() = CommentNames.firstName(authorFullName, authorMissing)
}

object CommentNames {
    /** First word of full_name; missing author or exactly "Deleted user" -> localized; other blank -> "Unknown member". */
    fun firstName(fullName: String?, authorMissing: Boolean = false): String {
        if (authorMissing || fullName == DELETED_USER_NAME) return str(R.string.deleted_user)
        val first = fullName?.trim()?.split(Regex("\\s+"))?.firstOrNull()?.takeIf { it.isNotEmpty() }
        return first ?: str(R.string.unknown_member)
    }
}

@Serializable
data class CommentAuthorRow(@SerialName("full_name") val fullName: String? = null, val username: String? = null)

@Serializable
data class CommentRow(
    val id: Long,
    @SerialName("expense_id") val expenseId: Long,
    @SerialName("author_id") val authorId: String,
    val body: String,
    @SerialName("created_at") val createdAt: String,
    @SerialName("edited_at") val editedAt: String? = null,
    val author: CommentAuthorRow? = null,
    val mentions: List<String> = emptyList(),
    val reactions: List<Reaction> = emptyList(),
) {
    fun toComment() = ExpenseComment(
        id, expenseId, authorId, author?.fullName, author == null, body,
        OffsetDateTime.parse(createdAt).toInstant(), editedAt?.let { OffsetDateTime.parse(it).toInstant() },
        mentions, reactions,
    )
}

@Serializable private data class NewComment(@SerialName("expense_id") val expenseId: Long, val body: String, val mentions: List<String>)
@Serializable private data class CommentChange(val body: String, val mentions: List<String>)

interface CommentsApi {
    suspend fun load(expenseId: Long): List<ExpenseComment>
    suspend fun insert(expenseId: Long, body: String): ExpenseComment
    suspend fun update(commentId: Long, body: String): ExpenseComment
    suspend fun delete(commentId: Long)

    /** With mentions (specs/reactions-mentions.md); fakes that don't care keep the two-argument calls. */
    suspend fun insert(expenseId: Long, body: String, mentions: List<String>): ExpenseComment = insert(expenseId, body)
    suspend fun update(commentId: Long, body: String, mentions: List<String>): ExpenseComment = update(commentId, body)
}

/** specs/expense-comments.md "Client calls". The client never sends author_id, group_id or timestamps. */
object SupabaseCommentsApi : CommentsApi {
    private const val SELECT = "id, expense_id, author_id, body, mentions, created_at, edited_at, " +
        "author:profiles!expense_comments_author_id_fkey(full_name, username), reactions:expense_comment_reactions(user_id, emoji)"

    override suspend fun load(expenseId: Long): List<ExpenseComment> =
        Backend.client.from("expense_comments").select(Columns.raw(SELECT)) {
            filter { eq("expense_id", expenseId) }
            order("created_at", Order.ASCENDING)
            order("id", Order.ASCENDING)
        }.decodeList<CommentRow>().map { it.toComment() }

    override suspend fun insert(expenseId: Long, body: String): ExpenseComment = insert(expenseId, body, emptyList())

    override suspend fun update(commentId: Long, body: String): ExpenseComment = update(commentId, body, emptyList())

    override suspend fun insert(expenseId: Long, body: String, mentions: List<String>): ExpenseComment =
        Backend.client.from("expense_comments").insert(NewComment(expenseId, body, mentions)) { select(Columns.raw(SELECT)) }
            .decodeSingle<CommentRow>().toComment()

    override suspend fun update(commentId: Long, body: String, mentions: List<String>): ExpenseComment =
        Backend.client.from("expense_comments").update(CommentChange(body, mentions)) {
            select(Columns.raw(SELECT))
            filter { eq("id", commentId) }
        }.decodeSingle<CommentRow>().toComment()

    override suspend fun delete(commentId: Long) {
        Backend.client.from("expense_comments").delete { filter { eq("id", commentId) } }
    }
}

/** Realtime for one expense sheet; [start] returns a stop function. */
interface CommentsLive {
    fun start(scope: CoroutineScope, expenseId: Long, onChange: () -> Unit, onDelete: (Long) -> Unit): () -> Unit

    /** Reactions added / removed in the group (specs/reactions-mentions.md R5): (commentId, reaction, added). */
    fun reactions(scope: CoroutineScope, groupId: String, onReaction: (Long, Reaction, Boolean) -> Unit): () -> Unit = {}
}

object SupabaseCommentsLive : CommentsLive {
    override fun start(scope: CoroutineScope, expenseId: Long, onChange: () -> Unit, onDelete: (Long) -> Unit): () -> Unit {
        // Unique per ViewModel: supabase-kt returns an existing channel with the same name, and
        // postgresChangeFlow after joining it throws (same trap as the group channel).
        val ch = Backend.client.channel("expense-comments-$expenseId-${java.util.UUID.randomUUID()}")
        ch.postgresChangeFlow<PostgresAction>(schema = "public") {
            table = "expense_comments"
            filter("expense_id", FilterOperator.EQ, expenseId)
        }.onEach { if (it !is PostgresAction.Delete) onChange() }.launchIn(scope)
        // Deletes can't be filtered; under RLS the old record carries only the id.
        ch.postgresChangeFlow<PostgresAction.Delete>(schema = "public") { table = "expense_comments" }
            .onEach { a -> a.oldRecord["id"]?.jsonPrimitive?.longOrNull?.let(onDelete) }.launchIn(scope)
        ch.onJoined(scope) { onChange() }
        scope.launch { runCatching { ch.subscribe() } }
        // The ViewModel scope is cancelled by the time this runs; unsubscribe on the client's own scope.
        return { AppScope.launch { runCatching { Backend.client.realtime.removeChannel(ch) } } }
    }

    override fun reactions(scope: CoroutineScope, groupId: String, onReaction: (Long, Reaction, Boolean) -> Unit): () -> Unit {
        val ch = Backend.client.channel("expense-comment-reactions-$groupId-${java.util.UUID.randomUUID()}")
        ch.postgresChangeFlow<PostgresAction.Insert>(schema = "public") {
            table = "expense_comment_reactions"
            filter("group_id", FilterOperator.EQ, groupId)
        }.onEach { a -> ReactionLogic.decode(a.record, "comment_id")?.let { (id, r) -> onReaction(id, r, true) } }.launchIn(scope)
        // Deletes can't be filtered; the old record is the whole primary key (comment_id, user_id, emoji).
        ch.postgresChangeFlow<PostgresAction.Delete>(schema = "public") { table = "expense_comment_reactions" }
            .onEach { a -> ReactionLogic.decode(a.oldRecord, "comment_id")?.let { (id, r) -> onReaction(id, r, false) } }.launchIn(scope)
        scope.launch { runCatching { ch.subscribe() } }
        return { AppScope.launch { runCatching { Backend.client.realtime.removeChannel(ch) } } }
    }
}
