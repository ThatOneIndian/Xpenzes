package com.hoshizora.xpenzes.feature.comments

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.RelativeTime
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.mentions.MentionCandidate
import com.hoshizora.xpenzes.feature.mentions.MentionStyle
import com.hoshizora.xpenzes.feature.mentions.MentionSuggestions
import com.hoshizora.xpenzes.feature.mentions.ReactionChips
import com.hoshizora.xpenzes.feature.mentions.ReactionEmoji
import com.hoshizora.xpenzes.feature.mentions.ReactionLogic
import com.hoshizora.xpenzes.feature.mentions.ReactionPickerRow
import com.hoshizora.xpenzes.feature.mentions.rememberComposerField
import com.hoshizora.xpenzes.feature.safety.BlockStore
import com.hoshizora.xpenzes.feature.safety.ReportKind
import com.hoshizora.xpenzes.feature.safety.ReportTarget
import com.hoshizora.xpenzes.feature.safety.SafetyActions
import com.hoshizora.xpenzes.feature.safety.SafetyMenuItems
import com.hoshizora.xpenzes.feature.safety.SafetyPerson
import com.hoshizora.xpenzes.feature.safety.rememberSafetyActions
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors

/**
 * Comments in the expense sheet (specs/expense-comments.md). The ViewModel gets its own store so the
 * realtime channel is left when the sheet closes (a sheet is not a navigation destination).
 */
@Composable
fun CommentsSection(
    expenseId: Long, me: String?, groupId: String? = null, modifier: Modifier = Modifier,
    /** Opens the sheet fully; scrolling can't lift the composer out of a half-open sheet's hidden part. */
    expandSheet: suspend () -> Unit = {},
) {
    val store = remember(expenseId) { ViewModelStore() }
    DisposableEffect(store) { onDispose { store.clear() } }
    val vm = remember(store) {
        ViewModelProvider.create(store, viewModelFactory {
            initializer { CommentsViewModel(expenseId, groupId = groupId, me = me) }
        })[CommentsViewModel::class.java]
    }
    val state by vm.state.collectAsStateWithLifecycle()
    LifecycleResumeEffect(vm) {
        vm.onResume()
        onPauseOrDispose { }
    }
    val blocked by BlockStore.shared.ids.collectAsStateWithLifecycle()
    CommentsContent(state.copy(comments = state.comments.filterNot { it.authorId in blocked }), me, vm::load, vm::onText, vm::submit, vm::startEdit, vm::cancelEdit, vm::delete, modifier,
        onReact = vm::toggleReaction, onPickMention = vm::pickMention, expandSheet = expandSheet)
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun CommentsContent(
    state: CommentsUiState, me: String?,
    onRetry: () -> Unit, onText: (String) -> Unit, onSubmit: () -> Unit,
    onEdit: (ExpenseComment) -> Unit, onCancelEdit: () -> Unit, onDelete: (ExpenseComment) -> Unit,
    modifier: Modifier = Modifier,
    onReact: (ExpenseComment, ReactionEmoji) -> Unit = { _, _ -> },
    onPickMention: (MentionCandidate) -> Unit = {},
    expandSheet: suspend () -> Unit = {},
) {
    var pendingDelete by remember { mutableStateOf<ExpenseComment?>(null) }
    val safety = rememberSafetyActions()
    Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = modifier.fillMaxWidth().testTag("expense_comments_section")) {
        Text(str(R.string.comments), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
        when (state.phase) {
            CommentsUiState.Phase.Loading -> Box(Modifier.fillMaxWidth().padding(8.dp), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = XpenzesColors.accent)
            }
            CommentsUiState.Phase.Error -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(str(R.string.couldnt_load_comments), color = XpenzesColors.danger, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("expense_comments_error"))
                LinkButton(str(R.string.try_again), "expense_comments_retry", onRetry)
            }
            CommentsUiState.Phase.Loaded ->
                if (state.comments.isEmpty()) {
                    Text(str(R.string.no_comments_yet), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.testTag("expense_comments_empty"))
                } else {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth().testTag("expense_comments_list")) {
                        state.comments.forEach { c ->
                            CommentRowView(c, mine = me != null && c.authorId == me, me = me, names = state.directory.names(c.mentions),
                                onEdit = { onEdit(c) }, onDelete = { pendingDelete = c }, onReact = { e -> onReact(c, e) }, safety = safety)
                        }
                    }
                }
        }
        Composer(state, onText, onSubmit, onCancelEdit, onPickMention, expandSheet)
    }
    pendingDelete?.let { c ->
        AlertDialog(
            modifier = Modifier.exposeTestTags(),
            onDismissRequest = { pendingDelete = null },
            title = { Text(str(R.string.delete_this_comment)) },
            text = { Text(str(R.string.this_cant_be_undone_2)) },
            confirmButton = {
                TextButton(onClick = { pendingDelete = null; onDelete(c) }, modifier = Modifier.testTag("expense_comment_delete_confirm")) {
                    Text(str(R.string.delete), color = XpenzesColors.danger)
                }
            },
            dismissButton = { TextButton(onClick = { pendingDelete = null }) { Text(str(R.string.cancel)) } },
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun CommentRowView(
    c: ExpenseComment, mine: Boolean, me: String?, names: List<String>,
    onEdit: () -> Unit, onDelete: () -> Unit, onReact: (ReactionEmoji) -> Unit, safety: SafetyActions,
) {
    var menu by remember { mutableStateOf(false) }
    // Everyone can react (specs/reactions-mentions.md); Edit / Delete stay for my own comments.
    Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.fillMaxWidth()) {
    Box(Modifier.fillMaxWidth()) {
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.fillMaxWidth().background(XpenzesColors.fill, RoundedCornerShape(Radii.md))
                .combinedClickable(onClick = {}, onLongClick = { menu = true })
                .padding(10.dp).testTag("expense_comment_row_${c.id}"),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(c.authorFirstName, color = XpenzesColors.text, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodySmall)
                val time = RelativeTime.format(c.createdAt)
                Text(if (c.editedAt != null) "$time ${str(R.string.edited)}" else time, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
            }
            Text(MentionStyle.annotated(c.body, names), color = XpenzesColors.text, style = MaterialTheme.typography.bodyMedium)
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, modifier = Modifier.exposeTestTags()) {
            ReactionPickerRow { e -> menu = false; onReact(e) }
            if (mine) {
                DropdownMenuItem(text = { Text(str(R.string.edit)) }, onClick = { menu = false; onEdit() }, modifier = Modifier.testTag("expense_comment_edit"))
                DropdownMenuItem(text = { Text(str(R.string.delete), color = XpenzesColors.danger) }, onClick = { menu = false; onDelete() },
                    modifier = Modifier.testTag("expense_comment_delete"))
            } else if (me != null) {
                SafetyMenuItems("expense_comment", ReportTarget(ReportKind.Comment, "${c.id}", SafetyPerson(c.authorId, c.authorFirstName)), safety) { menu = false }
            }
        }
    }
    ReactionChips(ReactionLogic.chips(c.reactions, me), "expense_comment_reaction_${c.id}", onReact)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Composer(
    state: CommentsUiState, onText: (String) -> Unit, onSubmit: () -> Unit, onCancelEdit: () -> Unit,
    onPickMention: (MentionCandidate) -> Unit, expandSheet: suspend () -> Unit,
) {
    // Keeps the suggestions, field and Send above the keyboard: the field alone only follows its cursor.
    val requester = remember { BringIntoViewRequester() }
    var focused by remember { mutableStateOf(false) }
    var height by remember { mutableIntStateOf(0) }
    val keyboard = WindowInsets.ime.getBottom(LocalDensity.current)
    LaunchedEffect(focused, keyboard, height, state.comments.size) {
        if (!focused) return@LaunchedEffect
        withFrameNanos {} // the new sizes are laid out by the next frame
        if (keyboard > 0) expandSheet() // Back closes the keyboard but keeps focus; the sheet may then stay half open
        requester.bringIntoView()
    }
    val field = rememberComposerField(state.text, state.picks, state.editing?.id, onText)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.bringIntoViewRequester(requester).onSizeChanged { height = it.height }) {
        MentionSuggestions(state.suggestions, onPickMention)
        OutlinedTextField(
            value = field.value,
            onValueChange = field.onChange,
            placeholder = { Text(str(R.string.add_a_comment), color = XpenzesColors.text.copy(alpha = 0.38f)) },
            maxLines = 5,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
            textStyle = MaterialTheme.typography.bodyLarge,
            shape = RoundedCornerShape(Radii.md),
            colors = OutlinedTextFieldDefaults.colors(
                focusedContainerColor = XpenzesColors.fill, unfocusedContainerColor = XpenzesColors.fill,
                focusedBorderColor = XpenzesColors.accent, unfocusedBorderColor = XpenzesColors.border,
                focusedTextColor = XpenzesColors.text, unfocusedTextColor = XpenzesColors.text, cursorColor = XpenzesColors.accent,
            ),
            modifier = Modifier.fillMaxWidth()
                .onFocusChanged { focused = it.isFocused }
                .testTag("expense_comment_field"),
        )
        if (state.tooLong) {
            Text(str(R.string.comments_can_be_at_most_1000_characters), color = XpenzesColors.danger, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("expense_comment_error"))
        }
        state.actionError?.let { Text(it, color = XpenzesColors.danger, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("expense_comment_error")) }
        Row(horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            if (state.editing != null) LinkButton(str(R.string.cancel), "expense_comment_cancel_edit", onCancelEdit)
            Button(
                onClick = onSubmit, enabled = state.canSend, shape = RoundedCornerShape(Radii.md),
                colors = ButtonDefaults.buttonColors(containerColor = XpenzesColors.accent, contentColor = XpenzesColors.background,
                    disabledContainerColor = XpenzesColors.accent.copy(alpha = 0.4f), disabledContentColor = XpenzesColors.background),
                modifier = Modifier.testTag("expense_comment_send"),
            ) { Text(str(if (state.editing != null) R.string.save else R.string.send)) }
        }
    }
}
