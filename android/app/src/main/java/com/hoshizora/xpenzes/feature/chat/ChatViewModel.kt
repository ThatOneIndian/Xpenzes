package com.hoshizora.xpenzes.feature.chat

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.text.UserText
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

enum class ComposerError { RateLimit, CouldntUpdate, CouldntDelete }

data class ChatUiState(
    val phase: Phase = Phase.Loading,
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
    /** Message being edited; Send becomes Save. */
    val editing: ChatMessage? = null,
    val saving: Boolean = false,
    val composerError: ComposerError? = null,
    val muted: Boolean = false,
    val offline: Boolean = false,
) {
    enum class Phase { Loading, Loaded, Error }

    val validation: UserText.Result get() = ChatValidation.validate(text)
    val tooLong: Boolean get() = validation is UserText.Result.TooLong
    val canSend: Boolean get() = validation is UserText.Result.Valid && !saving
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
) : ViewModel() {
    private val _state = MutableStateFlow(ChatUiState())
    val state: StateFlow<ChatUiState> = _state.asStateFlow()

    private val stopLive: () -> Unit
    private var visible = false
    private var firstPageLoaded = false
    private var heartbeat: Job? = null
    private var wasOffline = false
    private val fetchingNames = mutableSetOf<String>()
    private var muteSeq = 0
    private var confirmedMuted = false
    private val muteLock = Mutex()
    private var loadJob: Job? = null
    private var retryJob: Job? = null
    private val deleting = mutableSetOf<Long>()

    init {
        stopLive = live.messages(viewModelScope, groupId, ::onLive)
        online.distinctUntilChanged().onEach(::onOnline).launchIn(viewModelScope)
        load()
        loadMuted()
    }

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
                    )
                }
                firstPageLoaded = true
                markRead()
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                _state.update { it.copy(phase = ChatUiState.Phase.Error) }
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
                    )
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                _state.update { it.copy(loadingOlder = false, olderFailed = true) }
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
            s.copy(messages = ChatMerge.upsert(s.messages, m)).withValidEdit()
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
        return if (cur == null || cur.isDeleted) copy(editing = null, text = "") else this
    }

    // Composer

    fun onText(value: String) = _state.update { it.copy(text = value, composerError = null) }

    fun startEdit(message: ChatMessage) {
        if (message.authorId != me || message.isDeleted) return
        _state.update { it.copy(editing = message, text = message.body, composerError = null) }
    }

    fun cancelEdit() = _state.update { it.copy(editing = null, text = "", composerError = null) }

    /** Send, or Save while editing. */
    fun submit() {
        val s = _state.value
        val body = (s.validation as? UserText.Result.Valid)?.body ?: return
        val editing = s.editing
        if (editing != null) { save(editing, body); return }
        val local = PendingMessage(newLocalId(), body, PendingStatus.Sending)
        _state.update { it.copy(pending = it.pending + local, text = "", composerError = null) }
        viewModelScope.launch { attempt(local.localId, body) }
    }

    /** Tap on a failed row. */
    fun retry(localId: String) {
        val p = _state.value.pending.firstOrNull { it.localId == localId } ?: return
        if (p.status != PendingStatus.Failed) return
        _state.update { s -> s.copy(pending = s.pending.map { if (it.localId == localId) it.copy(status = PendingStatus.Sending) else it }) }
        viewModelScope.launch { attempt(localId, p.body) }
    }

    private suspend fun attempt(localId: String, body: String) {
        try {
            val created = api.send(groupId, body)
            // The realtime echo may have added it already: upsert dedupes by id.
            _state.update { s -> s.copy(pending = s.pending.filterNot { it.localId == localId }, messages = ChatMerge.upsert(s.messages, created)) }
        } catch (e: Throwable) {
            if (e is CancellationException) throw e
            val limited = ChatErrors.isRateLimit(e)
            _state.update { s ->
                s.copy(
                    pending = s.pending.map { if (it.localId == localId) it.copy(status = PendingStatus.Failed, autoRetry = !limited) else it },
                    composerError = if (limited) ComposerError.RateLimit else s.composerError,
                )
            }
        }
    }

    private fun save(editing: ChatMessage, body: String) {
        // Saving unchanged text does nothing.
        if (body == editing.body || _state.value.saving) return
        _state.update { it.copy(saving = true, composerError = null) }
        viewModelScope.launch {
            try {
                val updated = api.edit(editing.id, body)
                _state.update { s ->
                    // Don't wipe a draft typed after Cancel while this was in flight.
                    val still = s.editing?.id == editing.id
                    s.copy(saving = false, text = if (still) "" else s.text, editing = if (still) null else s.editing,
                        messages = ChatMerge.upsert(s.messages, updated))
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                _state.update { it.copy(saving = false, composerError = ComposerError.CouldntUpdate) }
            }
        }
    }

    fun delete(message: ChatMessage) {
        if (message.authorId != me || message.isDeleted) return
        if (!deleting.add(message.id)) return // a double tap on Delete
        viewModelScope.launch {
            try {
                val deleted = api.delete(message.id)
                _state.update { s -> s.copy(messages = ChatMerge.upsert(s.messages, deleted), composerError = null).withValidEdit() }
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
            try { api.markRead(groupId) } catch (e: Throwable) { if (e is CancellationException) throw e }
        }
    }

    /** The chat is on screen and the app is in the foreground. */
    fun onResume() {
        if (visible) return
        visible = true
        heartbeat?.cancel()
        heartbeat = viewModelScope.launch {
            while (true) {
                try { api.setOpen(groupId, true) } catch (e: Throwable) { if (e is CancellationException) throw e }
                delay(heartbeatMs)
            }
        }
        if (firstPageLoaded) markRead() // back from the background
    }

    /** The chat left the screen or the app went to the background. */
    fun onPause() {
        if (!visible) return
        visible = false
        heartbeat?.cancel()
        bestEffort.launch { try { api.setOpen(groupId, false) } catch (e: Throwable) { if (e is CancellationException) throw e } }
    }

    override fun onCleared() = stopLive()
}
