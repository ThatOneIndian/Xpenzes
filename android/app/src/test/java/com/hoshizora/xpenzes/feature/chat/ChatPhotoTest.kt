package com.hoshizora.xpenzes.feature.chat

import com.hoshizora.xpenzes.Fixtures
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.Instant

/** specs/chat-photos.md: sizes (fixture), decoding, sending, captions and clean-up. */
@OptIn(ExperimentalCoroutinesApi::class)
class ChatPhotoTest {
    private val dispatcher = UnconfinedTestDispatcher(TestCoroutineScheduler())
    @Before fun setUp() = Dispatchers.setMain(dispatcher)
    @After fun tearDown() = Dispatchers.resetMain()

    private class Api : ChatApi {
        val log = mutableListOf<String>()
        val paths = mutableListOf<String>()
        var uploadGate: CompletableDeferred<Unit>? = null
        var failUpload = false
        var failInsert = false
        var cleanUps = 0
        private var nextId = 1L
        private fun row(body: String, photo: ChatPhotoRef?): ChatMessage {
            val id = nextId++
            return ChatMessage(id, "g", "me", body, Instant.EPOCH.plusSeconds(id), null, null, photo = photo)
        }

        override suspend fun page(groupId: String, beforeId: Long?, limit: Int): List<ChatRow> = emptyList()
        override suspend fun send(groupId: String, body: String): ChatMessage { log += "text $body"; return row(body, null) }
        override suspend fun edit(messageId: Long, body: String) =
            ChatMessage(messageId, "g", "me", body, Instant.EPOCH.plusSeconds(messageId), Instant.EPOCH.plusSeconds(99), null, photo = ChatPhotoRef(paths[0], 40, 30))
        override suspend fun delete(messageId: Long) =
            ChatMessage(messageId, "g", "me", "", Instant.EPOCH.plusSeconds(messageId), null, Instant.EPOCH.plusSeconds(99))
        override suspend fun unread(): List<GroupUnread> = emptyList()
        override suspend fun markRead(groupId: String) {}
        override suspend fun setMuted(groupId: String, muted: Boolean) = muted
        override suspend fun setOpen(groupId: String, open: Boolean) {}
        override suspend fun authorName(userId: String) = AuthorName("Ana")
        override suspend fun uploadPhoto(path: String, jpeg: ByteArray) {
            log += "upload"; paths += path
            uploadGate?.await()
            if (failUpload) error("offline")
        }
        override suspend fun sendPhoto(groupId: String, body: String, mentions: List<String>, photo: ChatPhotoRef): ChatMessage {
            log += "photo $body"
            if (failInsert) error("offline")
            return row(body, photo)
        }
        override suspend fun cleanUpPhotos() { cleanUps++ }
    }

    private object NoLive : ChatLive {
        override fun messages(scope: CoroutineScope, groupId: String, onMessage: (ChatMessage) -> Unit, onJoined: () -> Unit): () -> Unit = {}
        override fun unreadChanges(scope: CoroutineScope, userId: String, onChange: () -> Unit): () -> Unit = {}
    }

    private val api = Api()
    private val remembered = mutableListOf<String>()
    private fun vm(photo: Boolean = true) = ChatViewModel(
        "g", "me", api, NoLive, flowOf(true), bestEffort = CoroutineScope(dispatcher), rememberPhoto = { path, _ -> remembered += path },
    ).also { if (photo) it.attachPhoto({ ChatPhotoDraft(byteArrayOf(1), 40, 30) }, { error("not expected") }) }
    private val ChatViewModel.s get() = state.value

    // Sizes and decoding

    private fun sizes(name: String, compute: (Int, Int) -> ChatPhoto.Size) {
        for (case in Fixtures.load("chatPhoto.json")[name]!!.jsonArray.map { it.jsonObject }) {
            fun JsonObject.n(key: String) = this[key]!!.jsonPrimitive.int
            val expected = case["expected"]!!.jsonObject
            assertEquals("$name $case", ChatPhoto.Size(expected.n("width"), expected.n("height")), compute(case.n("width"), case.n("height")))
        }
    }

    @Test fun uploadSizesMatchTheFixture() = sizes("uploadSize", ChatPhoto::uploadSize)
    @Test fun displaySizesMatchTheFixture() = sizes("displaySize", ChatPhoto::displaySize)

    @Test fun pathIsLowercaseGroupAuthorFile() =
        assertTrue(Regex("abc/def/[0-9a-f-]{36}\\.jpg").matches(ChatPhoto.newPath("ABC", "DEF")))

    @Test fun realtimeRecordCarriesThePhoto() {
        fun record(photo: Boolean) = buildJsonObject {
            put("id", 7); put("group_id", "g"); put("author_id", "me"); put("body", ""); put("created_at", "2026-12-22T10:00:00.1+00:00")
            if (photo) { put("photo_path", "g/me/f.jpg"); put("photo_width", 1600); put("photo_height", 1200) }
        }
        assertEquals(ChatPhotoRef("g/me/f.jpg", 1600, 1200), RealtimeRecords.message(record(true))?.photo)
        assertNull(RealtimeRecords.message(record(false))?.photo)
    }

    // Sending

    @Test fun photoWithoutTextCanBeSent() {
        val vm = vm()
        assertTrue(vm.s.canSend)
        vm.submit()
        assertEquals(listOf("upload", "photo "), api.log)
        assertEquals(ChatPhotoRef(api.paths[0], 40, 30), vm.s.messages.single().photo)
        assertTrue(vm.s.pending.isEmpty() && vm.s.photo == null && !vm.s.canSend)
        assertEquals(api.paths, remembered) // not downloaded again
    }

    @Test fun removingThePhotoDisablesSend() {
        val vm = vm()
        vm.removePhoto()
        assertFalse(vm.s.canSend)
    }

    @Test fun tooLongCaptionBlocksSend() {
        val vm = vm()
        vm.onText("a".repeat(2001))
        assertFalse(vm.s.canSend)
    }

    @Test fun unreadablePhotoIsReported() {
        val vm = vm(photo = false)
        var failed = false
        vm.attachPhoto({ error("not an image") }, { failed = true })
        assertTrue(failed)
        assertTrue(vm.s.photo == null && !vm.s.preparingPhoto)
    }

    @Test fun textTypedAfterAPhotoArrivesAfterIt() {
        val gate = CompletableDeferred<Unit>().also { api.uploadGate = it }
        val vm = vm()
        vm.onText("Lunch!")
        vm.submit()
        vm.onText("yum")
        vm.submit()
        assertEquals(listOf("upload"), api.log)
        assertEquals(2, vm.s.pending.size)
        gate.complete(Unit)
        assertEquals(listOf("upload", "photo Lunch!", "text yum"), api.log)
        assertTrue(vm.s.pending.isEmpty())
    }

    @Test fun retryAfterAFailedUploadUsesANewFile() {
        api.failUpload = true
        val vm = vm()
        vm.submit()
        assertEquals(PendingStatus.Failed, vm.s.pending.single().status)
        api.failUpload = false
        vm.retry(vm.s.pending.single().localId)
        assertTrue(vm.s.pending.isEmpty())
        assertEquals(2, api.paths.size)
        assertNotEquals(api.paths[0], api.paths[1])
    }

    @Test fun retryAfterAFailedInsertReusesTheFile() {
        api.failInsert = true
        val vm = vm()
        vm.submit()
        assertEquals(api.paths.single(), vm.s.pending.single().uploadedPath)
        api.failInsert = false
        vm.retry(vm.s.pending.single().localId)
        assertTrue(vm.s.pending.isEmpty())
        assertEquals(listOf("upload", "photo ", "photo "), api.log)
    }

    // Edit and delete

    @Test fun captionCanBeEmptiedButNotThePlainText() {
        val vm = vm()
        vm.onText("Lunch!")
        vm.submit()
        vm.startEdit(vm.s.messages.single())
        vm.onText("")
        assertTrue(vm.s.canSend)
        vm.submit()
        assertNull(vm.s.editing)
        assertEquals("", vm.s.messages.single().body)
        assertNotNull(vm.s.messages.single().photo)

        vm.onText("plain")
        vm.submit()
        vm.startEdit(vm.s.messages.last())
        vm.onText(" ")
        assertFalse(vm.s.canSend)
    }

    @Test fun deletingAPhotoMessageRemovesItsFile() {
        val vm = vm()
        vm.submit()
        vm.delete(vm.s.messages.single())
        assertTrue(vm.s.messages.single().isDeleted)
        assertEquals(1, api.cleanUps)
        // A text message has no file to remove.
        vm.onText("plain")
        vm.submit()
        vm.delete(vm.s.messages.last())
        assertEquals(1, api.cleanUps)
    }
}
