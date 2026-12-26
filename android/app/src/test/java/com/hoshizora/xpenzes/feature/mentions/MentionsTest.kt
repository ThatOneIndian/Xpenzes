package com.hoshizora.xpenzes.feature.mentions

import com.hoshizora.xpenzes.Fixtures
import com.hoshizora.xpenzes.feature.chat.AuthorName
import com.hoshizora.xpenzes.feature.chat.ChatApi
import com.hoshizora.xpenzes.feature.chat.ChatLive
import com.hoshizora.xpenzes.feature.chat.ChatMessage
import com.hoshizora.xpenzes.feature.chat.ChatRow
import com.hoshizora.xpenzes.feature.chat.ChatViewModel
import com.hoshizora.xpenzes.feature.chat.ComposerError
import com.hoshizora.xpenzes.feature.chat.GroupUnread
import com.hoshizora.xpenzes.feature.comments.CommentsApi
import com.hoshizora.xpenzes.feature.comments.CommentsLive
import com.hoshizora.xpenzes.feature.comments.CommentsViewModel
import com.hoshizora.xpenzes.feature.comments.ExpenseComment
import com.hoshizora.xpenzes.feature.notifications.NotificationRenderer
import com.hoshizora.xpenzes.feature.notifications.PushRoute
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.Instant

/** Every case of shared/fixtures/mentions.json (specs/reactions-mentions.md M2-M3). */
class MentionsFixtureTest {
    private val fixture = Fixtures.load("mentions.json")
    private fun cases(section: String): List<JsonObject> = (fixture[section] as JsonArray).map { it.jsonObject }
    private fun JsonObject.s(key: String) = getValue(key).jsonPrimitive.content
    private fun JsonObject.sOrNull(key: String) = get(key)?.takeIf { it !is JsonNull }?.jsonPrimitive?.content

    @Test fun query() {
        assertTrue(cases("query").size >= 10)
        cases("query").forEach { c -> assertEquals(c.s("text"), c.sOrNull("expected"), MentionText.query(c.s("text"))) }
    }

    @Test fun insert() = cases("insert").forEach { c -> assertEquals(c.s("text"), c.s("expected"), MentionText.insert(c.s("text"), c.s("name"))) }

    @Test fun resolve() = cases("resolve").forEach { c ->
        val picks = c.getValue("picked").jsonArray.map { MentionPick(it.jsonObject.s("id"), it.jsonObject.s("name")) }
        val expected = c.getValue("expected").jsonArray.map { it.jsonPrimitive.content }
        assertEquals(c.s("text"), expected, MentionText.resolve(c.s("text"), picks))
    }

    @Test fun ranges() = cases("ranges").forEach { c ->
        val names = c.getValue("names").jsonArray.map { it.jsonPrimitive.content }
        val expected = c.getValue("expected").jsonArray.map { r -> r.jsonArray.let { listOf(it[0].jsonPrimitive.int, it[1].jsonPrimitive.int) } }
        val got = MentionText.ranges(c.s("body"), names).map { listOf(it.first, it.last - it.first + 1) }
        assertEquals(c.s("body"), expected, got)
    }

    @Test fun match() = cases("match").forEach { c ->
        assertEquals("${c.s("query")} ${c.s("fullName")}", c.getValue("expected").jsonPrimitive.boolean,
            MentionText.matches(c.s("query"), c.s("fullName"), c.sOrNull("username")))
    }
}

class ReactionsMentionsLogicTest {
    @Test fun paletteOrderAndTags() {
        assertEquals(listOf("👍", "❤️", "😂", "😮", "😢", "🎉"), ReactionEmoji.entries.map { it.emoji })
        assertEquals(listOf("thumbs_up", "heart", "laugh", "wow", "sad", "party"), ReactionEmoji.entries.map { it.tagName })
        assertEquals(listOf(0x2764, 0xFE0F), ReactionEmoji.Heart.emoji.codePoints().toArray().toList())
    }

    @Test fun chipsInPaletteOrderWithMine() {
        val list = listOf(Reaction("o", "🎉"), Reaction("me", "👍"), Reaction("o", "👍"), Reaction("o", "x"))
        val chips = ReactionLogic.chips(list, "me")
        assertEquals(listOf(ReactionEmoji.ThumbsUp, ReactionEmoji.Party), chips.map { it.emoji })
        assertEquals(listOf(2, 1), chips.map { it.count })
        assertEquals(listOf(true, false), chips.map { it.mine })
    }

    @Test fun toggleAddsThenRemoves() {
        val (added, wasAdded) = ReactionLogic.toggled(emptyList(), ReactionEmoji.Laugh, "me")
        assertTrue(wasAdded); assertEquals(listOf(Reaction("me", "😂")), added)
        val (removed, again) = ReactionLogic.toggled(added + Reaction("o", "😂"), ReactionEmoji.Laugh, "me")
        assertTrue(!again); assertEquals(listOf(Reaction("o", "😂")), removed)
    }

    @Test fun realtimeRecordDecodes() {
        val rec = buildJsonObject { put("message_id", 7); put("user_id", "u"); put("emoji", "🎉") }
        assertEquals(7L to Reaction("u", "🎉"), ReactionLogic.decode(rec, "message_id"))
        assertNull(ReactionLogic.decode(buildJsonObject { put("message_id", 7) }, "message_id"))
    }

    @Test fun candidatesSkipMeAndUnnamed() {
        val list = MentionDirectory.candidates(listOf(Triple("me", "Me Too", null), Triple("a", "Sam Lee", "slee"),
            Triple("b", "Deleted user", null), Triple("c", "  ", null), Triple("d", null, null)), "me")
        assertEquals(listOf(MentionCandidate("a", "Sam Lee", "slee")), list)
        assertEquals("Sam", list[0].firstName)
    }

    /** Someone who is mentioned sees their own name highlighted, but is never offered it. */
    @Test fun aMentionOfMeIsHighlighted() {
        val dir = MentionDirectory.of(listOf(Triple("me", "John Doe", null), Triple("a", "Sam Lee", null)), "me")
        assertEquals(listOf("John", "Sam"), dir.names(listOf("me", "a", "gone")))
        assertTrue(dir.suggestions("@j").isEmpty())
        assertTrue(dir.picks(listOf("me")).isEmpty())
        assertNull(MentionDirectory.of(listOf(Triple("me", null, null)), "me").self)
    }

    @Test fun suggestionsFollowTheTrailingQuery() {
        val sam = MentionCandidate("s", "Sam Lee", null); val kai = MentionCandidate("k", "Kai Sato", "kai")
        assertEquals(listOf(sam, kai), MentionText.suggestions("hi @s", listOf(sam, kai)))
        assertEquals(listOf(kai), MentionText.suggestions("hi @k", listOf(sam, kai)))
        assertTrue(MentionText.suggestions("hi", listOf(sam, kai)).isEmpty())
        assertEquals(5, MentionText.suggestions("@", (0..7).map { MentionCandidate("$it", "Al $it", null) }).size)
        assertTrue(MentionDirectory(true, listOf(sam)).suggestions("@s").isEmpty())
    }

    private val strings = com.hoshizora.xpenzes.feature.notifications.StringsXmlLookup.EN

    @Test fun notificationKindsRender() {
        val p = buildJsonObject { put("sender", "Sam Lee"); put("description", "Dinner"); put("preview", "@Kai hi"); put("group_name", "Trip") }
        assertEquals("Sam mentioned you on \"Dinner\": @Kai hi", NotificationRenderer.text("comment_mention", p, strings))
        assertEquals("Sam mentioned you in Trip: @Kai hi", NotificationRenderer.text("chat_mention", p, strings))
        assertEquals("Sam\u3055\u3093\u304cTrip\u3067\u3042\u306a\u305f\u3092\u30e1\u30f3\u30b7\u30e7\u30f3\u3057\u307e\u3057\u305f: @Kai hi",
            NotificationRenderer.text("chat_mention", p, com.hoshizora.xpenzes.feature.notifications.StringsXmlLookup.JA))
        assertEquals("New Mention", NotificationRenderer.title("chat_mention", "chat_mention", strings))
        assertNull(NotificationRenderer.text("chat_mention", buildJsonObject { put("sender", "Sam"); put("preview", "x") }, strings))
    }

    @Test fun chatMentionPushOpensTheChat() {
        val g = "3f1c2b4a-0000-4000-8000-000000000001"
        assertEquals(PushRoute.Chat(g), PushRoute.from(mapOf("type" to "chat_mention", "group_id" to g)))
        assertEquals(PushRoute.Notifications, PushRoute.from(mapOf("type" to "comment", "group_id" to g)))
    }
}

private class FakeReactions : ReactionApi {
    val calls = mutableListOf<String>()
    var addError: Throwable? = null
    var removeError: Throwable? = null
    override suspend fun add(itemId: Long, emoji: String) { calls += "add $itemId $emoji"; addError?.let { throw it } }
    override suspend fun remove(itemId: Long, userId: String, emoji: String) { calls += "remove $itemId $emoji"; removeError?.let { throw it } }
}

@OptIn(ExperimentalCoroutinesApi::class)
class ReactionsMentionsViewModelTest {
    private val dispatcher = UnconfinedTestDispatcher()
    @Before fun setUp() = Dispatchers.setMain(dispatcher)
    @After fun tearDown() = Dispatchers.resetMain()

    private val sam = MentionCandidate("sam", "Sam Lee", "slee")
    private val directory = MentionDirectoryApi { _, _ -> MentionDirectory(false, listOf(sam)) }

    private fun comment(id: Long, body: String, reactions: List<Reaction> = emptyList()) =
        ExpenseComment(id, 7, "alex", "Alex Kim", false, body, Instant.EPOCH.plusSeconds(id), null, reactions = reactions)

    private inner class Comments : CommentsApi {
        val rows = mutableListOf(comment(1, "hi"))
        val sentMentions = mutableListOf<List<String>>()
        override suspend fun load(expenseId: Long) = rows.toList()
        override suspend fun insert(expenseId: Long, body: String) = error("two-argument insert")
        override suspend fun update(commentId: Long, body: String) = error("two-argument update")
        override suspend fun delete(commentId: Long) {}
        override suspend fun insert(expenseId: Long, body: String, mentions: List<String>): ExpenseComment {
            sentMentions += mentions
            return comment(100L + sentMentions.size, body).copy(mentions = mentions).also { rows += it }
        }
    }

    private class NoLive : CommentsLive {
        var onReaction: (Long, Reaction, Boolean) -> Unit = { _, _, _ -> }
        override fun start(scope: CoroutineScope, expenseId: Long, onChange: () -> Unit, onDelete: (Long) -> Unit): () -> Unit = {}
        override fun reactions(scope: CoroutineScope, groupId: String, onReaction: (Long, Reaction, Boolean) -> Unit): () -> Unit {
            this.onReaction = onReaction; return {}
        }
    }

    @Test fun commentReactionToggleRevertAndLive() {
        val api = Comments(); val live = NoLive(); val reactions = FakeReactions()
        val vm = CommentsViewModel(7, api, live, groupId = "g", me = "me", reactions = reactions, directoryApi = directory)
        val c = vm.state.value.comments.single()
        vm.toggleReaction(c, ReactionEmoji.ThumbsUp)
        assertEquals(listOf(Reaction("me", "👍")), vm.state.value.comments.single().reactions)
        reactions.removeError = RuntimeException("offline")
        vm.toggleReaction(c, ReactionEmoji.ThumbsUp)
        assertEquals(listOf(Reaction("me", "👍")), vm.state.value.comments.single().reactions) // reverted
        assertEquals("Couldn't update your reaction.", vm.state.value.actionError)
        live.onReaction(1, Reaction("o", "🎉"), true)
        live.onReaction(99, Reaction("o", "🎉"), true) // not shown: ignored
        assertEquals(2, vm.state.value.comments.single().reactions.size)
        live.onReaction(1, Reaction("o", "🎉"), false)
        assertEquals(1, vm.state.value.comments.single().reactions.size)
        assertEquals(listOf("add 1 👍", "remove 1 👍"), reactions.calls)
    }

    @Test fun commentMentionsAreSentResolved() {
        val api = Comments()
        val vm = CommentsViewModel(7, api, NoLive(), groupId = "g", me = "me", reactions = FakeReactions(), directoryApi = directory)
        vm.onText("thanks @s")
        assertEquals(listOf(sam), vm.state.value.suggestions)
        vm.pickMention(sam)
        assertEquals("thanks @Sam ", vm.state.value.text)
        assertTrue(vm.state.value.suggestions.isEmpty())
        vm.onText(vm.state.value.text + "you rock")
        vm.submit()
        assertEquals(listOf(listOf("sam")), api.sentMentions)
        assertTrue(vm.state.value.picks.isEmpty())
        vm.onText("@s"); vm.pickMention(sam); vm.onText("never mind")
        vm.submit()
        assertEquals(emptyList<String>(), api.sentMentions.last())
    }

    private class Chat : ChatApi {
        val sent = mutableListOf<Pair<String, List<String>>>()
        var rows = listOf<ChatRow>()
        override suspend fun page(groupId: String, beforeId: Long?, limit: Int) = rows
        override suspend fun send(groupId: String, body: String): ChatMessage = error("two-argument send")
        override suspend fun edit(messageId: Long, body: String): ChatMessage = error("unused")
        override suspend fun delete(messageId: Long): ChatMessage = error("unused")
        override suspend fun unread() = emptyList<GroupUnread>()
        override suspend fun markRead(groupId: String) {}
        override suspend fun setMuted(groupId: String, muted: Boolean) = muted
        override suspend fun setOpen(groupId: String, open: Boolean) {}
        override suspend fun authorName(userId: String) = AuthorName(null)
        override suspend fun send(groupId: String, body: String, mentions: List<String>): ChatMessage {
            sent += body to mentions
            return ChatMessage(500L + sent.size, groupId, "me", body, Instant.now(), null, null, mentions)
        }
    }

    private class ChatLiveFake : ChatLive {
        var onMessage: (ChatMessage) -> Unit = {}
        var onReaction: (Long, Reaction, Boolean) -> Unit = { _, _, _ -> }
        override fun messages(scope: CoroutineScope, groupId: String, onMessage: (ChatMessage) -> Unit, onJoined: () -> Unit): () -> Unit { this.onMessage = onMessage; return {} }
        override fun unreadChanges(scope: CoroutineScope, userId: String, onChange: () -> Unit): () -> Unit = {}
        override fun reactions(scope: CoroutineScope, groupId: String, onReaction: (Long, Reaction, Boolean) -> Unit): () -> Unit {
            this.onReaction = onReaction; return {}
        }
    }

    private fun chatVm(api: Chat, live: ChatLive, reactions: ReactionApi = FakeReactions(), dir: MentionDirectoryApi? = directory) =
        ChatViewModel("g", "me", api, live, MutableSharedFlow(replay = 1), bestEffort = CoroutineScope(dispatcher),
            reactionApi = reactions, directoryApi = dir)

    private val bobMessage = ChatMessage(1, "g", "bob", "hi", Instant.EPOCH, null, null)

    @Test fun chatReactionsFromPageRealtimeAndDuplicate() {
        val api = Chat().apply { rows = listOf(ChatRow(bobMessage, AuthorName("Bob"), listOf(Reaction("bob", "🎉")))) }
        val live = ChatLiveFake(); val reactions = FakeReactions()
        val vm = chatVm(api, live, reactions)
        assertEquals(listOf(1), vm.state.value.chips(bobMessage, "me").map { it.count })
        live.onReaction(1, Reaction("cy", "🎉"), true)
        live.onReaction(99, Reaction("cy", "🎉"), true)
        assertEquals(listOf(2), vm.state.value.chips(bobMessage, "me").map { it.count })
        reactions.addError = mockk<PostgrestRestException> { every { code } returns "23505"; every { message } returns "dup" }
        vm.toggleReaction(bobMessage, ReactionEmoji.Party)
        assertEquals(true, vm.state.value.chips(bobMessage, "me").single().mine) // duplicate = success
        assertNull(vm.state.value.composerError)
        reactions.addError = RuntimeException("offline")
        vm.toggleReaction(bobMessage, ReactionEmoji.Heart)
        assertEquals(ComposerError.CouldntReact, vm.state.value.composerError)
        assertEquals(listOf(ReactionEmoji.Party), vm.state.value.chips(bobMessage, "me").map { it.emoji }) // reverted
        // a soft delete clears them
        live.onMessage(bobMessage.copy(body = "", deletedAt = Instant.EPOCH.plusSeconds(5)))
        assertNull(vm.state.value.reactions[1])
    }

    @Test fun chatMentionsTravelWithThePendingMessage() {
        val api = Chat()
        val vm = chatVm(api, ChatLiveFake())
        vm.onText("@sl"); vm.pickMention(sam); vm.onText(vm.state.value.text + "lunch?")
        vm.submit()
        assertEquals(listOf("@Sam lunch?" to listOf("sam")), api.sent)
    }

    @Test fun directChatsOfferNoSuggestions() {
        val vm = chatVm(Chat(), ChatLiveFake(), dir = MentionDirectoryApi { _, _ -> MentionDirectory(true, listOf(sam)) })
        vm.onText("@s")
        assertTrue(vm.state.value.suggestions.isEmpty())
    }
}
