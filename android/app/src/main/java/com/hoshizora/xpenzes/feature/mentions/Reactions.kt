package com.hoshizora.xpenzes.feature.mentions

import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.feature.comments.DELETED_USER_NAME
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put

/** The six reactions (specs/reactions-mentions.md R1), in display order; [tagName] goes into test tags. */
enum class ReactionEmoji(val emoji: String, val tagName: String) {
    ThumbsUp("👍", "thumbs_up"),
    Heart("❤️", "heart"),
    Laugh("😂", "laugh"),
    Wow("😮", "wow"),
    Sad("😢", "sad"),
    Party("🎉", "party");

    companion object {
        fun of(emoji: String): ReactionEmoji? = entries.firstOrNull { it.emoji == emoji }
    }
}

/** One reaction row: who reacted with what. */
@Serializable
data class Reaction(@SerialName("user_id") val userId: String, val emoji: String)

/** One chip: an emoji, how many reacted with it, and whether I did. */
data class ReactionChip(val emoji: ReactionEmoji, val count: Int, val mine: Boolean)

object ReactionLogic {
    /** Chips in palette order, only emoji with at least one reaction (unknown emoji are ignored). */
    fun chips(reactions: List<Reaction>, me: String?): List<ReactionChip> = ReactionEmoji.entries.mapNotNull { e ->
        val matching = reactions.filter { it.emoji == e.emoji }
        if (matching.isEmpty()) null
        else ReactionChip(e, matching.map { it.userId }.toSet().size, me != null && matching.any { it.userId == me })
    }

    /** Adds my reaction, or removes it when I already reacted with that emoji (R2). Second = added. */
    fun toggled(reactions: List<Reaction>, emoji: ReactionEmoji, me: String): Pair<List<Reaction>, Boolean> {
        val mine = Reaction(me, emoji.emoji)
        return if (mine in reactions) reactions.filterNot { it == mine } to false else (reactions + mine) to true
    }

    fun adding(r: Reaction, to: List<Reaction>): List<Reaction> = if (r in to) to else to + r

    fun applied(list: List<Reaction>, r: Reaction, added: Boolean): List<Reaction> =
        if (added) adding(r, list) else list.filterNot { it == r }

    /** R4: a duplicate add (23505) means it is already there, which is what we wanted. */
    fun isAlreadyDone(e: Throwable): Boolean = e is PostgrestRestException && e.code == "23505"

    /** A reaction from a realtime record (`comment_id` / `message_id`, `user_id`, `emoji`). */
    fun decode(record: JsonObject, itemKey: String): Pair<Long, Reaction>? {
        fun text(name: String): String? = (record[name] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.contentOrNull
        val id = (record[itemKey] as? JsonPrimitive)?.let { it.longOrNull ?: it.contentOrNull?.toLongOrNull() } ?: return null
        val user = text("user_id") ?: return null
        val emoji = text("emoji") ?: return null
        return id to Reaction(user, emoji)
    }
}

/** Reaction writes (specs/reactions-mentions.md, Client calls). */
interface ReactionApi {
    suspend fun add(itemId: Long, emoji: String)
    suspend fun remove(itemId: Long, userId: String, emoji: String)
}

/** `expense_comment_reactions` (key `comment_id`) or `group_message_reactions` (key `message_id`). */
class SupabaseReactionApi(private val table: String, private val key: String) : ReactionApi {
    override suspend fun add(itemId: Long, emoji: String) {
        Backend.client.from(table).insert(buildJsonObject { put(key, itemId); put("emoji", emoji) })
    }

    override suspend fun remove(itemId: Long, userId: String, emoji: String) {
        Backend.client.from(table).delete { filter { eq(key, itemId); eq("user_id", userId); eq("emoji", emoji) } }
    }

    companion object {
        val comments = SupabaseReactionApi("expense_comment_reactions", "comment_id")
        val messages = SupabaseReactionApi("group_message_reactions", "message_id")
    }
}

/** The group's members someone could mention, and whether it is a direct group (no mentions there). */
data class MentionDirectory(
    val isDirect: Boolean,
    val candidates: List<MentionCandidate>,
    /** Me: never offered as a suggestion, but others can mention me and that is highlighted. */
    val self: MentionCandidate? = null,
) {
    /** First names to highlight for the given mentioned ids, mine included (unknown ids are skipped). */
    fun names(ids: List<String>): List<String> =
        ids.mapNotNull { id -> (candidates.firstOrNull { it.userId == id } ?: self?.takeIf { it.userId == id })?.firstName }

    fun picks(ids: List<String>): List<MentionPick> =
        ids.mapNotNull { id -> candidates.firstOrNull { it.userId == id }?.let { MentionPick(id, it.firstName) } }

    fun suggestions(draft: String): List<MentionCandidate> =
        if (isDirect) emptyList() else MentionText.suggestions(draft, candidates)

    companion object {
        val EMPTY = MentionDirectory(isDirect = true, candidates = emptyList())

        /** Accepted members other than me, without names that read "Deleted user" / "Unknown member" (M2). */
        fun candidates(rows: List<Triple<String, String?, String?>>, me: String?): List<MentionCandidate> =
            rows.mapNotNull { (id, name, username) ->
                if (id == me || name == null || name == DELETED_USER_NAME || MentionText.firstWord(name) == null) null
                else MentionCandidate(id, name, username)
            }

        /** The directory of a normal group from its accepted members, [me] included. */
        fun of(rows: List<Triple<String, String?, String?>>, me: String?): MentionDirectory =
            MentionDirectory(false, candidates(rows, me), self = candidates(rows.filter { it.first == me }, null).firstOrNull())
    }
}

fun interface MentionDirectoryApi {
    suspend fun load(groupId: String, me: String?): MentionDirectory
}

object SupabaseMentionDirectoryApi : MentionDirectoryApi {
    @Serializable private data class GroupRow(@SerialName("is_direct") val isDirect: Boolean? = null)
    @Serializable private data class Profile(@SerialName("full_name") val fullName: String? = null, val username: String? = null)
    @Serializable private data class MemberRow(@SerialName("user_id") val userId: String, val profiles: Profile? = null)

    override suspend fun load(groupId: String, me: String?): MentionDirectory = coroutineScope {
        val group = async {
            Backend.client.from("groups").select(Columns.list("is_direct")) { filter { eq("id", groupId) } }.decodeSingle<GroupRow>()
        }
        val members = async {
            Backend.client.from("group_members").select(Columns.raw("user_id, profiles(full_name, username)")) {
                filter { eq("group_id", groupId); eq("status", "accepted") }
                order("id", Order.ASCENDING)
            }.decodeList<MemberRow>()
        }
        if (group.await().isDirect == true) MentionDirectory(true, emptyList())
        else MentionDirectory.of(members.await().map { Triple(it.userId, it.profiles?.fullName, it.profiles?.username) }, me)
    }
}
