package com.hoshizora.xpenzes.feature.chat

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.text.UserText
import com.hoshizora.xpenzes.feature.mentions.MentionCandidate
import com.hoshizora.xpenzes.feature.mentions.MentionDirectory
import com.hoshizora.xpenzes.feature.mentions.MentionDirectoryApi
import com.hoshizora.xpenzes.feature.mentions.MentionPick
import com.hoshizora.xpenzes.feature.mentions.MentionText
import com.hoshizora.xpenzes.feature.mentions.Reaction
import com.hoshizora.xpenzes.feature.mentions.ReactionApi
import com.hoshizora.xpenzes.feature.mentions.ReactionChip
import com.hoshizora.xpenzes.feature.mentions.ReactionEmoji
import com.hoshizora.xpenzes.feature.mentions.ReactionLogic
import com.hoshizora.xpenzes.feature.mentions.SupabaseReactionApi
import com.hoshizora.xpenzes.feature.safety.SafetyError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.UUID

/** Why the chat closed (rule 20): the group is known to be deleted, or it is that or I'm out of it. */
enum class ChatClosed { Deleted, NoAccess }

enum class ComposerError { RateLimit, CouldntUpdate, CouldntDelete, CouldntReact, Offensive, NoContact }

data class ChatUiState(
    val phase: Phase = Phase.Loading,
    /** Set once the group is gone; nothing is sent after that. */
    val closed: ChatClosed? = null,
    /** Server messages, oldest first. */
    val messages: List<ChatMessage> = emptyList(),
    /** Own messages not on the server yet, oldest first. */
    val pending: List<PendingMessage> = emptyList(),
    val names: Map<String, AuthorName> = emptyMap(),
    /** False once the server returned a page shorter than 50. */
    val hasMore: Boolean = true,
    val loadingOlder: Boolean = false,
    val olderFailed: Boolean = false,
    val text: String = "",
    /** The picked photo, sent with [text] as its caption (specs/chat-photos.md). */
    val photo: ChatPhotoDraft? = null,
    val preparingPhoto: Boolean = false,
    /** Message being edited; Send becomes Save. */
    val editing: ChatMessage? = null,
    val saving: Boolean = false,
    val composerError: ComposerError? = null,
    val muted: Boolean = false,
    val offline: Boolean = false,
    /** Reactions by message id (specs/reactions-mentions.md R1-R2), apart from the rows so merges can't drop them. */
    val reactions: Map<Long, List<Reaction>> = emptyMap(),
    /** Who can be mentioned (M2); empty until loaded and in direct chats. */
    val directory: MentionDirectory = MentionDirectory.EMPTY,
    /** Users picked from the suggestions for the current text (M3). */
    val picks: List<MentionPick> = emptyList(),
) {
    enum class Phase { Loading, Loaded, Error }

    /** The chat as someone who blocked these people sees it (specs/chat-safety.md rule 2). */
    fun without(blocked: Set<String>): ChatUiState =
        if (messages.none { it.authorId in blocked }) this else copy(messages = messages.filterNot { it.authorId in blocked })

    val suggestions: List<MentionCandidate> get() = directory.suggestions(text)

    fun chips(m: ChatMessage, me: String?): List<ReactionChip> =
        if (m.isDeleted) emptyList() else ReactionLogic.chips(reactions[m.id].orEmpty(), me)

    val validation: UserText.Result get() = ChatValidation.validate(text)
    val tooLong: Boolean get() = validation is UserText.Result.TooLong
    /** Text, or a photo with an optional caption; an edited photo's caption may become empty. */
    val canSend: Boolean get() = closed == null && !saving && !preparingPhoto && body != null

    /** The trimmed body to send; null when there is nothing (or too much) to send. */
    val body: String? get() = when (val v = validation) {
        is UserText.Result.Valid -> v.body
        UserText.Result.Empty -> "".takeIf { if (editing == null) photo != null else editing.photo != null }
        UserText.Result.TooLong -> null
    }
}

/** One per open chat screen (specs/group-chat.md). */
class ChatViewModel(
    private val groupId: String,
    private val me: String?,
    private val api: ChatApi = SupabaseChatApi,
    live: ChatLive = SupabaseChatLive,
    online: Flow<Boolean>,
    /** For calls that must outlive this ViewModel (leaving the chat). */
    private val bestEffort: CoroutineScope = AppScope,
    private val heartbeatMs: Long = 30_000,
    private val newLocalId: () -> String = { UUID.randomUUID().toString() },
    private val reactionApi: ReactionApi = SupabaseReactionApi.messages,
    /** Null (tests): nobody can be mentioned. ChatScreen passes the live one. */
    private val directoryApi: MentionDirectoryApi? = null,
    /** Keeps my own sent photo so it isn't downloaded again. */
    private val rememberPhoto: suspend (String, ByteArray) -> Unit = ChatPhotoStore::seed,
) : ViewModel() {
    private val _state = MutableStateFlow(ChatUiState())
    val state: StateFlow<ChatUiState> = _state.asStateFlow()

    private val stopLive: () -> Unit
    private val stopReactions: () -> Unit
    private val stopMembership: () -> Unit
    private var visible = false
    private var firstPageLoaded = false
    private var heartbeat: Job? = null
    private var wasOffline = false
    private val fetchingNames = mutableSetOf<String>()
    private var muteSeq = 0
    private var confirmedMuted = false
    private val muteLock = Mutex()
    private var loadJob: Job? = null
    private var catchUpJob: Job? = null
    private var retryJob: Job? = null
    private val deleting = mutableSetOf<Long>()
    /** The newest photo being sent; later messages wait for it, so they arrive after it (chat-photos rule 5). */
    private var photoJob: Job? = null

    init {
        stopLive = live.messages(viewModelScope, groupId, ::onLive, onJoined = ::catchUp)
        stopReactions = live.reactions(viewModelScope, groupId) { id, r, added -> applyReaction(id, r, added) }
        stopMembership = if (me == null) ({}) else live.membershipEnded(viewModelScope, groupId, me) { close(ChatClosed.NoAccess) }
        online.distinctUntilChanged().onEach(::onOnline).launchIn(viewModelScope)
        load()
        loadMuted()
        loadDirectory()
    }

    // The group is gone (rule 20)

    private fun close(reason: ChatClosed) {
        heartbeat?.cancel()
        // The server answers the same whether it was deleted or I'm out of it; the list of deleted groups tells.
        if (reason == ChatClosed.NoAccess && _state.value.closed == null) viewModelScope.launch {
            if (runCatching { api.wasGroupDeleted(groupId) }.getOrDefault(false)) close(ChatClosed.Deleted)
        }
        _state.update { s ->
            // Both signs can arrive, in either order; knowing it was deleted wins.
            if (s.closed == ChatClosed.Deleted) s
            else s.copy(closed = reason, pending = emptyList(), text = "", photo = null, editing = null, picks = emptyList(), composerError = null)
        }
    }

    /** Closes the chat when the server says I'm not in this group (any more). */
    private fun closeIfNoAccess(e: Throwable): Boolean =
        ChatErrors.isNoAccess(e).also { if (it) close(ChatClosed.NoAccess) }

    private fun loadDirectory() {
        val api = directoryApi ?: return
        viewModelScope.launch {
            try {
                val dir = api.load(groupId, me)
                _state.update { it.copy(directory = dir) }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
            }
        }
    }

    // Mentions (M2-M4)

    fun pickMention(c: MentionCandidate) = _state.update { s ->
        s.copy(text = MentionText.insert(s.text, c.firstName),
            picks = if (s.picks.size < MentionText.MAX_MENTIONS) s.picks + MentionPick(c.userId, c.firstName) else s.picks)
    }

    // Reactions (R2, R4, R5)

    /** A reaction added or removed (realtime, or a revert); only for loaded messages that aren't deleted. */
    fun applyReaction(messageId: Long, r: Reaction, added: Boolean) = _state.update { s ->
        val m = s.messages.firstOrNull { it.id == messageId }
        if (m == null || m.isDeleted) s
        else s.copy(reactions = s.reactions + (messageId to ReactionLogic.applied(s.reactions[messageId].orEmpty(), r, added)))
    }

    fun toggleReaction(message: ChatMessage, emoji: ReactionEmoji) {
        val me = me ?: return
        if (message.isDeleted) return
        val (_, added) = ReactionLogic.toggled(_state.value.reactions[message.id].orEmpty(), emoji, me)
        val mine = Reaction(me, emoji.emoji)
        applyReaction(message.id, mine, added)
        viewModelScope.launch {
            try {
                if (added) reactionApi.add(message.id, emoji.emoji) else reactionApi.remove(message.id, me, emoji.emoji)
                _state.update { if (it.composerError == ComposerError.CouldntReact) it.copy(composerError = null) else it }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                if (added && ReactionLogic.isAlreadyDone(e)) return@launch
                applyReaction(message.id, mine, !added)
                _state.update { it.copy(composerError = ComposerError.CouldntReact) }
            }
        }
    }

    private fun List<ChatRow>.reactionMap(): Map<Long, List<Reaction>> = associate { it.message.id to it.reactions }

    // Loading

    /** First page (spinner, error, retry). */
    fun load() {
        if (loadJob?.isActive == true) return // a double tap on "Try again"
        _state.update { it.copy(phase = ChatUiState.Phase.Loading) }
        loadJob = viewModelScope.launch {
            try {
                val page = api.page(groupId, null)
                _state.update { s ->
                    s.copy(
                        phase = ChatUiState.Phase.Loaded,
                        messages = ChatMerge.mergePage(s.messages, page.map { it.message }),
                        names = s.names + page.authors(),
                        hasMore = page.size >= ChatMerge.PAGE_SIZE,
                        reactions = s.reactions + page.reactionMap(),
                    )
                }
                firstPageLoaded = true
                markRead()
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                if (!closeIfNoAccess(e)) _state.update { it.copy(phase = ChatUiState.Phase.Error) }
            }
        }
    }

    /** What realtime missed while the app was in the background or reconnecting (rule 8). Keeps what is shown if it fails. */
    private fun catchUp() {
        catchUpJob?.cancel()
        catchUpJob = viewModelScope.launch {
            loadJob?.join()
            if (!firstPageLoaded) return@launch
            try {
                val page = api.page(groupId, null)
                val shown = _state.value.messages.mapTo(HashSet()) { it.id }
                _state.update { s ->
                    val newest = page.map { it.message }
                    val merged = ChatMerge.catchUp(s.messages, newest)
                    s.copy(
                        messages = merged ?: ChatMerge.mergePage(emptyList(), newest),
                        names = s.names + page.authors(),
                        hasMore = if (merged == null) true else s.hasMore,
                        olderFailed = if (merged == null) false else s.olderFailed,
                        reactions = s.reactions + page.reactionMap(),
                    ).withValidEdit()
                }
                if (visible && page.any { it.message.id !in shown && it.message.authorId != me && !it.message.isDeleted }) markRead()
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                closeIfNoAccess(e)
            }
        }
    }

    /** The next older page (rule 7); [retry] after a failure. */
    fun loadOlder() {
        val s = _state.value
        if (s.phase != ChatUiState.Phase.Loaded || !s.hasMore || s.loadingOlder || s.olderFailed) return
        fetchOlder()
    }

    fun retryOlder() {
        val s = _state.value
        if (s.phase != ChatUiState.Phase.Loaded || !s.hasMore || s.loadingOlder) return
        fetchOlder()
    }

    private fun fetchOlder() {
        val before = ChatMerge.cursor(_state.value.messages) ?: return
        _state.update { it.copy(loadingOlder = true, olderFailed = false) }
        viewModelScope.launch {
            try {
                val page = api.page(groupId, before)
                // Merged into whatever is shown now: a realtime message may have arrived meanwhile.
                _state.update { s ->
                    s.copy(
                        messages = ChatMerge.mergePage(s.messages, page.map { it.message }),
                        names = s.names + page.authors(),
                        hasMore = page.size >= ChatMerge.PAGE_SIZE,
                        loadingOlder = false,
                        reactions = s.reactions + page.reactionMap(),
                    )
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                val gone = closeIfNoAccess(e)
                _state.update { it.copy(loadingOlder = false, olderFailed = !gone) }
            }
        }
    }

    private fun List<ChatRow>.authors(): Map<String, AuthorName> =
        mapNotNull { r -> r.author?.let { r.message.authorId to it } }.toMap()

    // Live (rule 8)

    private fun onLive(m: ChatMessage) {
        var isNew = false
        _state.update { s ->
            isNew = s.messages.none { it.id == m.id }
            s.copy(messages = ChatMerge.upsert(s.messages, m), reactions = if (m.isDeleted) s.reactions - m.id else s.reactions).withValidEdit()
        }
        if (m.authorId !in _state.value.names) fetchName(m.authorId)
        if (isNew && m.authorId != me && !m.isDeleted && visible && firstPageLoaded) markRead()
    }

    /** Realtime rows carry no author name: fetch it once (rule on Realtime). */
    private fun fetchName(authorId: String) {
        if (!fetchingNames.add(authorId)) return
        viewModelScope.launch {
            try {
                val name = api.authorName(authorId)
                _state.update { it.copy(names = it.names + (authorId to name)) }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                fetchingNames.remove(authorId) // try again with the next message
            }
        }
    }

    /** A message that was deleted (here or elsewhere) can't be edited any more. */
    private fun ChatUiState.withValidEdit(): ChatUiState {
        val e = editing ?: return this
        val cur = messages.firstOrNull { it.id == e.id }
        return if (cur == null || cur.isDeleted) copy(editing = null, text = "", picks = emptyList()) else this
    }

    // Composer

    fun onText(value: String) = _state.update { it.copy(text = value, composerError = null) }

    fun startEdit(message: ChatMessage) {
        if (message.authorId != me || message.isDeleted) return
        _state.update { it.copy(editing = message, text = message.body, composerError = null, picks = it.directory.picks(message.mentions)) }
    }

    fun cancelEdit() = _state.update { it.copy(editing = null, text = "", composerError = null, picks = emptyList()) }

    /** Takes the photo [read] returns; [onFailed] when it couldn't be read. */
    fun attachPhoto(read: suspend () -> ChatPhotoDraft, onFailed: () -> Unit) {
        if (_state.value.preparingPhoto) return
        _state.update { it.copy(preparingPhoto = true) }
        viewModelScope.launch {
            try {
                val photo = read()
                _state.update { it.copy(photo = photo) }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                onFailed()
            } finally {
                _state.update { it.copy(preparingPhoto = false) }
            }
        }
    }

    fun removePhoto() = _state.update { it.copy(photo = null) }

    /** Send, or Save while editing. */
    fun submit() {
        val s = _state.value
        if (!s.canSend) return
        val body = s.body ?: return
        val editing = s.editing
        val mentions = if (s.directory.isDirect) emptyList() else MentionText.resolve(body, s.picks)
        if (editing != null) { save(editing, body, mentions); return }
        val local = PendingMessage(newLocalId(), body, PendingStatus.Sending, mentions = mentions, photo = s.photo)
        _state.update { it.copy(pending = it.pending + local, text = "", photo = null, composerError = null, picks = emptyList()) }
        launchAttempt(local)
    }

    /** Tap on a failed row. */
    fun retry(localId: String) {
        val p = _state.value.pending.firstOrNull { it.localId == localId } ?: return
        if (p.status != PendingStatus.Failed) return
        _state.update { s -> s.copy(pending = s.pending.map { if (it.localId == localId) it.copy(status = PendingStatus.Sending) else it }) }
        launchAttempt(p)
    }

    /** Texts go out side by side; anything sent after a photo waits until the photo is sent or failed. */
    private fun launchAttempt(p: PendingMessage) {
        val previous = photoJob
        val job = viewModelScope.launch {
            previous?.join()
            attempt(p.localId, p.body)
        }
        if (p.photo != null) photoJob = job
    }

    private suspend fun attempt(localId: String, body: String) {
        if (_state.value.closed != null) return // it was waiting for a photo
        try {
            val item = _state.value.pending.firstOrNull { it.localId == localId }
            val created = if (item?.photo == null) api.send(groupId, body, item?.mentions.orEmpty()) else sendPhoto(item, item.photo)
            // The realtime echo may have added it already: upsert dedupes by id.
            _state.update { s -> s.copy(pending = s.pending.filterNot { it.localId == localId }, messages = ChatMerge.upsert(s.messages, created)) }
        } catch (e: Throwable) {
            if (e is CancellationException) throw e
            if (closeIfNoAccess(e)) return
            refusal(e)?.let { refused(localId, it); return }
            val limited = ChatErrors.isRateLimit(e)
            _state.update { s ->
                s.copy(
                    pending = s.pending.map { if (it.localId == localId) it.copy(status = PendingStatus.Failed, autoRetry = !limited) else it },
                    composerError = if (limited) ComposerError.RateLimit else s.composerError,
                )
            }
        }
    }

    /** What the server refuses for good: the same message can't succeed later (specs/chat-safety.md rule 14). */
    private fun refusal(e: Throwable): ComposerError? = when (SafetyError.from(e)) {
        SafetyError.Offensive -> ComposerError.Offensive
        SafetyError.NoContact -> ComposerError.NoContact
        else -> null
    }

    /** Back into an empty composer to change it; otherwise it stays as "Not sent". */
    private fun refused(localId: String, error: ComposerError) = _state.update { s ->
        val item = s.pending.firstOrNull { it.localId == localId } ?: return@update s
        if (s.text.isBlank() && s.photo == null && !s.preparingPhoto && s.editing == null) {
            s.copy(pending = s.pending - item, text = item.body, photo = item.photo, picks = s.directory.picks(item.mentions), composerError = error)
        } else {
            s.copy(pending = s.pending.map { if (it.localId == localId) it.copy(status = PendingStatus.Failed, autoRetry = false) else it }, composerError = error)
        }
    }

    /** Uploads the file unless an earlier try did, then posts the message (chat-photos rule 5). */
    private suspend fun sendPhoto(item: PendingMessage, photo: ChatPhotoDraft): ChatMessage {
        val path = item.uploadedPath ?: ChatPhoto.newPath(groupId, checkNotNull(me)).also { path ->
            api.uploadPhoto(path, photo.jpeg)
            _state.update { s -> s.copy(pending = s.pending.map { if (it.localId == item.localId) it.copy(uploadedPath = path) else it }) }
            rememberPhoto(path, photo.jpeg)
        }
        return api.sendPhoto(groupId, item.body, item.mentions, ChatPhotoRef(path, photo.width, photo.height))
    }

    private fun save(editing: ChatMessage, body: String, mentions: List<String>) {
        // Saving unchanged text does nothing.
        if ((body == editing.body && mentions == editing.mentions) || _state.value.saving) return
        _state.update { it.copy(saving = true, composerError = null) }
        viewModelScope.launch {
            try {
                val updated = api.edit(editing.id, body, mentions)
                _state.update { s ->
                    // Don't wipe a draft typed after Cancel while this was in flight.
                    val still = s.editing?.id == editing.id
                    s.copy(saving = false, text = if (still) "" else s.text, editing = if (still) null else s.editing,
                        picks = if (still) emptyList() else s.picks,
                        messages = ChatMerge.upsert(s.messages, updated))
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                _state.update { it.copy(saving = false, composerError = refusal(e) ?: ComposerError.CouldntUpdate) }
            }
        }
    }

    fun delete(message: ChatMessage) {
        if (message.authorId != me || message.isDeleted) return
        if (!deleting.add(message.id)) return // a double tap on Delete
        viewModelScope.launch {
            try {
                val deleted = api.delete(message.id)
                _state.update { s -> s.copy(messages = ChatMerge.upsert(s.messages, deleted), reactions = s.reactions - message.id, composerError = null).withValidEdit() }
                if (message.photo != null) bestEffort.launch { api.cleanUpPhotos() }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                _state.update { it.copy(composerError = ComposerError.CouldntDelete) }
            } finally {
                deleting.remove(message.id)
            }
        }
    }

    // Network (rule 3, rule 19)

    private fun onOnline(isOnline: Boolean) {
        _state.update { it.copy(offline = !isOnline) }
        if (!isOnline) { wasOffline = true; return }
        if (!wasOffline) return
        wasOffline = false
        retryFailedInOrder()
    }

    /** Failed messages are retried once, in order, one after the other; rate-limited ones are not. */
    private fun retryFailedInOrder() {
        val previous = retryJob
        // One batch at a time: a second reconnect (flapping) waits for the first, so order holds
        // and no message is in flight twice.
        retryJob = viewModelScope.launch {
            previous?.join()
            val ids = _state.value.pending.filter { it.status == PendingStatus.Failed && it.autoRetry }.map { it.localId }
            if (ids.isEmpty()) return@launch
            _state.update { s -> s.copy(pending = s.pending.map { if (it.localId in ids) it.copy(status = PendingStatus.Sending) else it }) }
            for (id in ids) {
                val body = _state.value.pending.firstOrNull { it.localId == id && it.status == PendingStatus.Sending }?.body ?: continue
                attempt(id, body)
            }
        }
    }

    // Mute (rule 12)

    private fun loadMuted() {
        viewModelScope.launch {
            try {
                val row = api.unread().firstOrNull { it.groupId == groupId } ?: return@launch
                if (muteSeq == 0) { confirmedMuted = row.muted; _state.update { it.copy(muted = row.muted) } }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
            }
        }
    }

    fun toggleMute() {
        val target = !_state.value.muted
        val seq = ++muteSeq
        _state.update { it.copy(muted = target) }
        // Serialized, so the server sees the taps in order; only the latest tap decides the toggle.
        viewModelScope.launch {
            muteLock.withLock {
                try {
                    val stored = api.setMuted(groupId, target)
                    confirmedMuted = stored
                    if (seq == muteSeq) _state.update { it.copy(muted = stored) }
                } catch (e: Throwable) {
                    if (e is CancellationException) throw e
                    if (seq == muteSeq) _state.update { it.copy(muted = confirmedMuted) } // silently
                }
            }
        }
    }

    // Read state and presence (rules 10, 13)

    /** In [bestEffort] so leaving the chat right after it loaded can't cancel it (badges clear on back). */
    private fun markRead() {
        bestEffort.launch {
            try { api.markRead(groupId) } catch (e: Throwable) { if (e is CancellationException) throw e; closeIfNoAccess(e) }
        }
    }

    /** The chat is on screen and the app is in the foreground. */
    fun onResume() {
        if (visible) return
        visible = true
        heartbeat?.cancel()
        if (_state.value.closed != null) return
        heartbeat = viewModelScope.launch {
            while (true) {
                // Also how a deletion that realtime missed is noticed (rule 20).
                try { api.setOpen(groupId, true) } catch (e: Throwable) {
                    if (e is CancellationException) throw e
                    if (closeIfNoAccess(e)) return@launch
                }
                delay(heartbeatMs)
            }
        }
        if (firstPageLoaded) { // back from the background
            markRead()
            catchUp()
        }
    }

    /** The chat left the screen or the app went to the background. */
    fun onPause() {
        if (!visible) return
        visible = false
        heartbeat?.cancel()
        bestEffort.launch { try { api.setOpen(groupId, false) } catch (e: Throwable) { if (e is CancellationException) throw e } }
    }

    override fun onCleared() { stopLive(); stopReactions(); stopMembership() }
}
