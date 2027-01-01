package com.hoshizora.xpenzes.feature.comments

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.feature.safety.SafetyError
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.mentions.MentionCandidate
import com.hoshizora.xpenzes.feature.mentions.MentionDirectory
import com.hoshizora.xpenzes.feature.mentions.MentionDirectoryApi
import com.hoshizora.xpenzes.feature.mentions.MentionPick
import com.hoshizora.xpenzes.feature.mentions.MentionText
import com.hoshizora.xpenzes.feature.mentions.Reaction
import com.hoshizora.xpenzes.feature.mentions.ReactionApi
import com.hoshizora.xpenzes.feature.mentions.ReactionEmoji
import com.hoshizora.xpenzes.feature.mentions.ReactionLogic
import com.hoshizora.xpenzes.feature.mentions.SupabaseMentionDirectoryApi
import com.hoshizora.xpenzes.feature.mentions.SupabaseReactionApi
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class CommentsUiState(
    val phase: Phase = Phase.Loading,
    val comments: List<ExpenseComment> = emptyList(),
    val text: String = "",
    /** Comment being edited; Send becomes Save. */
    val editing: ExpenseComment? = null,
    val inFlight: Boolean = false,
    /** Post / update / delete failure, shown under the composer. */
    val actionError: String? = null,
    /** Who can be mentioned (specs/reactions-mentions.md M2); empty until loaded and in direct groups. */
    val directory: MentionDirectory = MentionDirectory.EMPTY,
    /** Users picked from the suggestions for the current text (M3). */
    val picks: List<MentionPick> = emptyList(),
) {
    val suggestions: List<MentionCandidate> get() = directory.suggestions(text)

    enum class Phase { Loading, Loaded, Error }

    val validation: CommentValidation.Result get() = CommentValidation.validate(text)
    val tooLong: Boolean get() = validation is CommentValidation.Result.TooLong
    val canSend: Boolean get() = validation is CommentValidation.Result.Valid && !inFlight
}

/** One per open expense sheet (specs/expense-comments.md). */
class CommentsViewModel(
    private val expenseId: Long,
    private val api: CommentsApi = SupabaseCommentsApi,
    live: CommentsLive = SupabaseCommentsLive,
    /** The expense's group (mention candidates, reaction events); null skips both. */
    private val groupId: String? = null,
    private val me: String? = null,
    private val reactions: ReactionApi = SupabaseReactionApi.comments,
    private val directoryApi: MentionDirectoryApi = SupabaseMentionDirectoryApi,
) : ViewModel() {
    private val _state = MutableStateFlow(CommentsUiState())
    val state: StateFlow<CommentsUiState> = _state.asStateFlow()

    private val stopLive: () -> Unit
    private val stopReactions: () -> Unit

    init {
        load()
        stopLive = live.start(viewModelScope, expenseId,
            onChange = { reload() },
            onDelete = { id -> if (_state.value.comments.any { it.id == id }) reload() })
        stopReactions = groupId?.let { g -> live.reactions(viewModelScope, g) { id, r, added -> applyReaction(id, r, added) } } ?: {}
        loadDirectory()
    }

    private fun loadDirectory() {
        val g = groupId ?: return
        viewModelScope.launch {
            try {
                val dir = directoryApi.load(g, me)
                _state.update { it.copy(directory = dir) }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                // No suggestions; comments work as before.
            }
        }
    }

    // Mentions (M2-M4)

    fun pickMention(c: MentionCandidate) = _state.update { s ->
        s.copy(text = MentionText.insert(s.text, c.firstName),
            picks = if (s.picks.size < MentionText.MAX_MENTIONS) s.picks + MentionPick(c.userId, c.firstName) else s.picks)
    }

    // Reactions (R2, R4, R5)

    /** A reaction added or removed elsewhere (realtime) or a revert; ignored for comments not shown. */
    fun applyReaction(commentId: Long, r: Reaction, added: Boolean) = _state.update { s ->
        s.copy(comments = s.comments.map { if (it.id == commentId) it.copy(reactions = ReactionLogic.applied(it.reactions, r, added)) else it })
    }

    fun toggleReaction(comment: ExpenseComment, emoji: ReactionEmoji) {
        val me = me ?: return
        val current = _state.value.comments.firstOrNull { it.id == comment.id } ?: return
        val (_, added) = ReactionLogic.toggled(current.reactions, emoji, me)
        val mine = Reaction(me, emoji.emoji)
        writeEpoch++
        applyReaction(comment.id, mine, added)
        viewModelScope.launch {
            try {
                if (added) reactions.add(comment.id, emoji.emoji) else reactions.remove(comment.id, me, emoji.emoji)
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                if (added && ReactionLogic.isAlreadyDone(e)) return@launch
                applyReaction(comment.id, mine, !added)
                _state.update { it.copy(actionError = str(R.string.couldnt_update_your_reaction)) }
            }
        }
    }

    /** Bumped by every local write; a load that started before it may be stale (e.g. resurrect a deleted row). */
    private var writeEpoch = 0
    private val deleting = mutableSetOf<Long>()

    /** Loading spinner or error state; retry uses this too. */
    fun load() {
        _state.update { it.copy(phase = CommentsUiState.Phase.Loading) }
        fetch(initial = true)
    }

    /** Live update: keeps what is on screen, and keeps it if the refresh fails. */
    private fun reload() = fetch(initial = false)

    /** The sheet is on screen again: realtime missed whatever happened in the background (rule 7). */
    fun onResume() { if (_state.value.phase == CommentsUiState.Phase.Loaded) reload() }

    private fun fetch(initial: Boolean) {
        val epoch = writeEpoch
        viewModelScope.launch {
            try {
                val list = api.load(expenseId)
                if (epoch != writeEpoch) {
                    // A local write finished while this was in flight; the result may predate it. Fetch again.
                    fetch(initial)
                    return@launch
                }
                _state.update { it.copy(phase = CommentsUiState.Phase.Loaded, comments = list).withValidEdit() }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                if (initial) _state.update { it.copy(phase = CommentsUiState.Phase.Error) }
            }
        }
    }

    /** A comment that was deleted elsewhere can't be edited any more. */
    private fun CommentsUiState.withValidEdit(): CommentsUiState {
        val e = editing ?: return this
        return if (comments.any { it.id == e.id }) this else copy(editing = null, text = "", picks = emptyList())
    }

    fun onText(value: String) = _state.update { it.copy(text = value, actionError = null) }

    fun startEdit(comment: ExpenseComment) = _state.update {
        it.copy(editing = comment, text = comment.body, actionError = null, picks = it.directory.picks(comment.mentions))
    }

    fun cancelEdit() = _state.update { it.copy(editing = null, text = "", actionError = null, picks = emptyList()) }

    /** Send, or Save while editing. Validates first; keeps the text on failure. */
    fun submit() {
        val s = _state.value
        val body = (s.validation as? CommentValidation.Result.Valid)?.body ?: return
        if (s.inFlight) return
        val editing = s.editing
        val mentions = if (s.directory.isDirect) emptyList() else MentionText.resolve(body, s.picks)
        // Saving unchanged text does nothing.
        if (editing != null && body == editing.body && mentions == editing.mentions) return
        _state.update { it.copy(inFlight = true, actionError = null) }
        viewModelScope.launch {
            try {
                if (editing == null) {
                    val created = api.insert(expenseId, body, mentions)
                    writeEpoch++
                    _state.update { cur ->
                        // Keep what was typed (or an edit that was started) while this was in flight.
                        val same = cur.text == s.text && cur.editing == null
                        cur.copy(inFlight = false, text = if (same) "" else cur.text, picks = if (same) emptyList() else cur.picks,
                            comments = cur.comments.upsert(created))
                    }
                } else {
                    val updated = api.update(editing.id, body, mentions)
                    writeEpoch++
                    _state.update { cur ->
                        // Only leave edit mode if this comment is still the one being edited.
                        val still = cur.editing?.id == editing.id
                        cur.copy(inFlight = false, text = if (still) "" else cur.text, picks = if (still) emptyList() else cur.picks,
                            editing = if (still) null else cur.editing, comments = cur.comments.upsert(updated))
                    }
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                val message = SafetyError.from(e)?.message ?: str(if (editing == null) R.string.couldnt_post_your_comment else R.string.couldnt_update_your_comment)
                _state.update { it.copy(inFlight = false, actionError = message) }
            }
        }
    }

    fun delete(comment: ExpenseComment) {
        // Already gone (deleted remotely or by an earlier confirm), or a delete is in flight: nothing to do.
        if (_state.value.comments.none { it.id == comment.id } || !deleting.add(comment.id)) return
        viewModelScope.launch {
            try {
                api.delete(comment.id)
                writeEpoch++
                _state.update { cur ->
                    val wasEditing = cur.editing?.id == comment.id
                    cur.copy(comments = cur.comments.filterNot { it.id == comment.id }, actionError = null,
                        editing = if (wasEditing) null else cur.editing, text = if (wasEditing) "" else cur.text)
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                // A live reload may have removed the row while the request failed: it is gone, so not an error.
                if (_state.value.comments.any { it.id == comment.id }) {
                    _state.update { it.copy(actionError = str(R.string.couldnt_delete_your_comment)) }
                }
            } finally {
                deleting.remove(comment.id)
            }
        }
    }

    override fun onCleared() { stopLive(); stopReactions() }
}

/** Replace by id (a live reload may already have added it), else append; oldest first, newest last. */
internal fun List<ExpenseComment>.upsert(c: ExpenseComment): List<ExpenseComment> =
    if (any { it.id == c.id }) map { if (it.id == c.id) c else it } else this + c
