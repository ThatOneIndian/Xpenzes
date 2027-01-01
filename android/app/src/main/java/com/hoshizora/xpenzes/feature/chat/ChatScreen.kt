package com.hoshizora.xpenzes.feature.chat

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.mentions.MentionStyle
import com.hoshizora.xpenzes.feature.mentions.MentionSuggestions
import com.hoshizora.xpenzes.feature.mentions.ReactionChips
import com.hoshizora.xpenzes.feature.mentions.ReactionPickerRow
import com.hoshizora.xpenzes.feature.mentions.SupabaseMentionDirectoryApi
import com.hoshizora.xpenzes.feature.mentions.rememberComposerField
import com.hoshizora.xpenzes.feature.safety.BlockStore
import com.hoshizora.xpenzes.feature.safety.ReportKind
import com.hoshizora.xpenzes.feature.safety.ReportTarget
import com.hoshizora.xpenzes.feature.safety.SafetyActions
import com.hoshizora.xpenzes.feature.safety.SafetyError
import com.hoshizora.xpenzes.feature.safety.SafetyMenuItems
import com.hoshizora.xpenzes.feature.safety.SafetyPerson
import com.hoshizora.xpenzes.feature.safety.rememberSafetyActions
import com.hoshizora.xpenzes.ui.components.KeepWindowStill
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import kotlinx.coroutines.flow.filter
import java.io.File
import java.time.LocalDate

/** Group chat (specs/group-chat.md). [title] is the group's display name, same as group detail. */
@Composable
fun ChatScreen(groupId: String, title: String, userId: String?, onBack: () -> Unit, onGroupGone: () -> Unit) {
    val context: Context = LocalContext.current.applicationContext
    val vm: ChatViewModel = viewModel(key = "chat-$groupId") {
        ChatViewModel(groupId, userId, online = ChatConnectivity.online(context), directoryApi = SupabaseMentionDirectoryApi)
    }
    val state by vm.state.collectAsStateWithLifecycle()
    // Foreground + on screen: presence heartbeat and mark-read (rules 10, 13).
    LifecycleResumeEffect(vm) {
        vm.onResume()
        onPauseOrDispose { vm.onPause() }
    }
    KeepWindowStill()
    val closed = state.closed
    val blocked by BlockStore.shared.ids.collectAsStateWithLifecycle()
    if (closed == null) ChatContent(remember(state, blocked) { state.without(blocked) }, title, userId, onBack, vm) else ClosedNotice(closed, title, onGroupGone)
}

/** Rule 20. The group screen behind the chat is gone too, so every way out leads to the groups list. */
@Composable
private fun ClosedNotice(reason: ChatClosed, title: String, onLeave: () -> Unit) {
    BackHandler(onBack = onLeave)
    Column(Modifier.fillMaxSize().testTag("chat_screen")) {
        TopBar(title, onBack = null)
        Column(
            Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(
                str(if (reason == ChatClosed.Deleted) R.string.this_group_was_deleted else R.string.this_group_was_deleted_or_youre_no_longer_in_it),
                color = XpenzesColors.text, textAlign = TextAlign.Center, modifier = Modifier.testTag("chat_closed"),
            )
            LinkButton(str(R.string.back_to_groups), "chat_closed_back", onLeave)
        }
    }
}

@Composable
private fun ChatContent(state: ChatUiState, title: String, me: String?, onBack: () -> Unit, vm: ChatViewModel) {
    var pendingDelete by remember { mutableStateOf<ChatMessage?>(null) }
    var openedPhoto by remember { mutableStateOf<Bitmap?>(null) }
    val safety = rememberSafetyActions()
    val listState = rememberLazyListState()
    // Set by the composer when I send: scroll to my message even if I had scrolled up.
    var stickToBottom by remember { mutableStateOf(true) }

    Column(Modifier.fillMaxSize().imePadding().testTag("chat_screen")) {
        TopBar(title, onBack) { MuteButton(state.muted, vm::toggleMute) }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when (state.phase) {
                ChatUiState.Phase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(color = XpenzesColors.accent)
                }
                ChatUiState.Phase.Error -> Column(
                    Modifier.fillMaxSize().padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(str(R.string.couldnt_load_messages), color = XpenzesColors.danger, modifier = Modifier.testTag("chat_error"))
                    LinkButton(str(R.string.try_again), "chat_retry", vm::load)
                }
                ChatUiState.Phase.Loaded -> {
                    if (state.messages.isEmpty() && state.pending.isEmpty()) {
                        Text(str(R.string.no_messages_yet_say_hello), color = XpenzesColors.textMuted, textAlign = TextAlign.Center,
                            modifier = Modifier.align(Alignment.Center).padding(24.dp).testTag("chat_empty"))
                    } else {
                        MessageList(state, me, listState, stickToBottom, { stickToBottom = it }, vm, onDelete = { pendingDelete = it },
                            onOpenPhoto = { openedPhoto = it }, safety = safety)
                    }
                }
            }
        }
        if (state.phase != ChatUiState.Phase.Error) {
            if (state.offline) {
                Text(str(R.string.youre_offline_messages_will_send_when_youre_back_online), color = XpenzesColors.textMuted,
                    style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().background(XpenzesColors.fill).padding(8.dp).testTag("chat_offline_banner"))
            }
            Composer(state, vm, onSent = { stickToBottom = true })
        }
    }

    openedPhoto?.let { ChatPhotoViewer(it) { openedPhoto = null } }
    pendingDelete?.let { m ->
        AlertDialog(
            modifier = Modifier.exposeTestTags(),
            onDismissRequest = { pendingDelete = null },
            title = { Text(str(R.string.delete_this_message)) },
            text = { Text(str(R.string.this_cant_be_undone_2)) },
            confirmButton = {
                TextButton(onClick = { pendingDelete = null; vm.delete(m) }, modifier = Modifier.testTag("chat_message_delete_confirm")) {
                    Text(str(R.string.delete), color = XpenzesColors.danger)
                }
            },
            dismissButton = { TextButton(onClick = { pendingDelete = null }) { Text(str(R.string.cancel)) } },
        )
    }
}

@Composable
private fun TopBar(title: String, onBack: (() -> Unit)?, action: @Composable () -> Unit = {}) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp)) {
        if (onBack != null) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) {
                Icon(Icons.Filled.ArrowBack, contentDescription = str(R.string.back), tint = XpenzesColors.text)
            }
        } else {
            Spacer(Modifier.size(width = 16.dp, height = 48.dp)) // keeps the bar's height without the button
        }
        Text(title, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 24.sp, color = XpenzesColors.text,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        action()
    }
}

@Composable
private fun MuteButton(muted: Boolean, onToggle: () -> Unit) {
    IconButton(
        onClick = onToggle,
        modifier = Modifier.testTag("chat_mute_toggle").semantics { contentDescription = if (muted) str(R.string.unmute) else str(R.string.mute) },
    ) {
        Icon(if (muted) BellOff else Icons.Filled.Notifications, contentDescription = null,
            tint = if (muted) XpenzesColors.textMuted else XpenzesColors.accent)
    }
}

/** Material "notifications_off" (the core icon set has only the plain bell). */
private val BellOff: ImageVector by lazy {
    ImageVector.Builder("BellOff", 24.dp, 24.dp, 24f, 24f).addPath(
        PathParser().parsePathString(
            "M20 18.69L7.84 6.14 5.27 3.49 4 4.76l2.8 2.8v.01c-.52.99-.8 2.16-.8 3.42v5l-2 2v1h13.73l2 2L21 19.72l-1-1.03z " +
                "M12 22c1.11 0 2-.89 2-2h-4c0 1.11.89 2 2 2z " +
                "m6-7.32V11c0-3.08-1.64-5.64-4.5-6.32V4c0-.83-.67-1.5-1.5-1.5s-1.5.67-1.5 1.5v.68c-.15.03-.29.08-.42.12-.1.03-.2.07-.3.11h-.01c-.01 0-.01 0-.02.01-.23.09-.46.2-.68.31 0 0-.01 0-.01.01L18 14.68z",
        ).toNodes(),
        fill = SolidColor(Color.Black),
    ).build()
}

@Composable
private fun MessageList(
    state: ChatUiState, me: String?, listState: LazyListState, stick: Boolean, setStick: (Boolean) -> Unit,
    vm: ChatViewModel, onDelete: (ChatMessage) -> Unit, onOpenPhoto: (Bitmap) -> Unit, safety: SafetyActions,
) {
    val items = remember(state.messages, state.pending, me) { ChatDisplay.build(state.messages, state.pending, me) }
    val today = remember(items) { LocalDate.now() } // re-read when the list changes, e.g. after midnight
    val showOlderRow = state.hasMore
    val total = items.size + if (showOlderRow) 1 else 0

    // Opens at the bottom.
    var positioned by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        if (total > 0) listState.scrollToItem(total - 1)
        positioned = true
    }
    // Scrolling to the top loads the next older page; keys keep the position when it is prepended.
    LaunchedEffect(positioned, showOlderRow) {
        if (!positioned || !showOlderRow) return@LaunchedEffect
        androidx.compose.runtime.snapshotFlow { listState.firstVisibleItemIndex }.filter { it == 0 }.collect { vm.loadOlder() }
    }
    // Prepending an older page must not move what the user is looking at. The loader row is index 0
    // and would stay the anchor, so remember the first visible message before the load and put it
    // back. Not a day separator: when the older page has messages from that same day, the separator
    // moves above them, and anchoring on it would jump to the top of the new page.
    var anchor by remember { mutableStateOf<Pair<String, Int>?>(null) }
    LaunchedEffect(state.loadingOlder) {
        if (state.loadingOlder) {
            anchor = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key.toString().startsWith("m_") }?.let { it.key.toString() to it.offset }
        } else {
            val a = anchor ?: return@LaunchedEffect
            anchor = null
            val idx = items.indexOfFirst { it.key == a.first }
            // requestScrollToItem, not scrollToItem: the latter is cancelled by a drag still in progress.
            if (idx >= 0) listState.requestScrollToItem(idx + if (showOlderRow) 1 else 0, -a.second)
        }
    }
    // Follow the bottom only while already there (rule 8). Item-count changes are not user scrolls.
    LaunchedEffect(listState) {
        var lastTotal = -1
        androidx.compose.runtime.snapshotFlow {
            val info = listState.layoutInfo
            Triple(info.visibleItemsInfo.lastOrNull()?.index ?: -1, info.totalItemsCount, listState.isScrollInProgress)
        }.collect { (last, count, _) ->
            if (last >= count - 1) setStick(true) else if (count == lastTotal) setStick(false)
            lastTotal = count
        }
    }
    val lastKey = items.lastOrNull()?.key
    val failedCount = state.pending.count { it.status == PendingStatus.Failed }
    LaunchedEffect(lastKey, state.pending.size, failedCount) {
        if (positioned && stick && total > 0) listState.animateScrollToItem(total - 1)
    }
    // The list gets shorter when the keyboard opens or a composer error appears. While at the
    // bottom, stay there, so the newest bubble and its "Not sent" caption aren't hidden behind them.
    val currentStick by androidx.compose.runtime.rememberUpdatedState(stick)
    val currentTotal by androidx.compose.runtime.rememberUpdatedState(total)
    LaunchedEffect(listState, positioned) {
        if (!positioned) return@LaunchedEffect
        var lastHeight = -1
        androidx.compose.runtime.snapshotFlow { listState.layoutInfo.viewportSize.height }.collect { h ->
            if (lastHeight > 0 && h < lastHeight && currentStick && currentTotal > 0) listState.requestScrollToItem(currentTotal - 1)
            lastHeight = h
        }
    }

    LazyColumn(
        state = listState,
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.fillMaxSize().testTag("chat_message_list"),
    ) {
        if (showOlderRow) item(key = "older") { LoadOlderRow(state.olderFailed, vm::retryOlder) }
        items(items, key = { it.key }) { item ->
            when (item) {
                is ChatItem.Day -> Text(
                    ChatDisplay.dayLabel(item.date, today), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelMedium,
                    textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp).testTag(item.testTag),
                )
                is ChatItem.Message -> MessageRow(item, state.names[item.message.authorId], onEdit = vm::startEdit, onDelete = onDelete,
                    state = state, me = me, vm = vm, onOpenPhoto = onOpenPhoto, safety = safety)
                is ChatItem.Local -> LocalRow(item, onRetry = { vm.retry(item.pending.localId) })
            }
        }
    }
}

@Composable
private fun LoadOlderRow(failed: Boolean, onRetry: () -> Unit) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().padding(8.dp).testTag("chat_load_older"),
    ) {
        if (failed) {
            LinkButton(str(R.string.try_again), "chat_retry", onRetry)
        } else {
            CircularProgressIndicator(color = XpenzesColors.accent, strokeWidth = 2.dp, modifier = Modifier.size(16.dp))
            Text(str(R.string.loading_earlier_messages), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MessageRow(
    item: ChatItem.Message, author: AuthorName?, onEdit: (ChatMessage) -> Unit, onDelete: (ChatMessage) -> Unit,
    state: ChatUiState, me: String?, vm: ChatViewModel, onOpenPhoto: (Bitmap) -> Unit, safety: SafetyActions,
) {
    val m = item.message
    var menu by remember { mutableStateOf(false) }
    // Reactions on any live message (specs/reactions-mentions.md); Edit / Delete only on my own.
    val canMenu = !m.isDeleted
    val name = if (item.mine) null else author?.firstName()
    Row(
        horizontalArrangement = if (item.mine) Arrangement.End else Arrangement.Start,
        verticalAlignment = Alignment.Top,
        modifier = Modifier.fillMaxWidth(),
    ) {
        if (!item.mine) {
            if (item.showName) Avatar(name) else Spacer(Modifier.size(28.dp))
            Spacer(Modifier.size(6.dp))
        }
        Box {
            Column(
                horizontalAlignment = if (item.mine) Alignment.End else Alignment.Start,
                modifier = Modifier.widthIn(max = 280.dp)
                    .then(if (canMenu) Modifier.combinedClickable(onClick = {}, onLongClick = { menu = true }) else Modifier)
                    .testTag(item.testTag),
            ) {
                if (!item.mine && item.showName && name != null) {
                    Text(name, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(start = 4.dp, bottom = 2.dp))
                }
                m.photo?.let { photo ->
                    ChatPhotoImage(photo, "chat_photo_${m.id}", onOpen = onOpenPhoto, onLongPress = { menu = true })
                    if (m.body.isNotEmpty()) Spacer(Modifier.size(4.dp))
                }
                if (m.photo == null || m.body.isNotEmpty()) Bubble(item.mine) {
                    if (m.isDeleted) Text(str(R.string.message_deleted), color = XpenzesColors.textMuted, fontStyle = FontStyle.Italic)
                    else Text(MentionStyle.annotated(m.body, state.directory.names(m.mentions), onAccent = item.mine), color = XpenzesColors.text)
                }
                ReactionChips(state.chips(m, me), "chat_reaction_${m.id}", { e -> vm.toggleReaction(m, e) },
                    Modifier.padding(top = 4.dp))
                val time = ChatDisplay.time(m.createdAt)
                Text(if (m.editedAt != null && !m.isDeleted) "$time ${str(R.string.edited)}" else time,
                    color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall, modifier = Modifier.padding(horizontal = 4.dp, vertical = 2.dp))
            }
            if (canMenu) DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, modifier = Modifier.exposeTestTags()) {
                ReactionPickerRow { e -> menu = false; vm.toggleReaction(m, e) }
                if (item.mine) {
                    DropdownMenuItem(text = { Text(str(R.string.edit)) }, onClick = { menu = false; onEdit(m) }, modifier = Modifier.testTag("chat_message_edit"))
                    DropdownMenuItem(text = { Text(str(R.string.delete), color = XpenzesColors.danger) }, onClick = { menu = false; onDelete(m) },
                        modifier = Modifier.testTag("chat_message_delete"))
                } else if (me != null) {
                    SafetyMenuItems("chat_message", ReportTarget(ReportKind.Message, "${m.id}", SafetyPerson(m.authorId, name ?: str(R.string.unknown))), safety) { menu = false }
                }
            }
        }
    }
}

@Composable
private fun Bubble(mine: Boolean, content: @Composable () -> Unit) {
    Box(
        Modifier.background(if (mine) XpenzesColors.accent.copy(alpha = 0.28f) else XpenzesColors.fill, RoundedCornerShape(Radii.lg))
            .padding(horizontal = 12.dp, vertical = 8.dp),
    ) { content() }
}

@Composable
private fun Avatar(name: String?) {
    Box(Modifier.size(28.dp).background(XpenzesColors.fill, CircleShape), contentAlignment = Alignment.Center) {
        Text(name?.takeIf { it.isNotEmpty() }?.let { String(Character.toChars(it.codePointAt(0))).uppercase() }.orEmpty(), color = XpenzesColors.text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun LocalRow(item: ChatItem.Local, onRetry: () -> Unit) {
    val failed = item.pending.status == PendingStatus.Failed
    Row(horizontalArrangement = Arrangement.End, modifier = Modifier.fillMaxWidth()) {
        Column(
            horizontalAlignment = Alignment.End,
            modifier = Modifier.widthIn(max = 280.dp)
                .then(if (failed) Modifier.clickable(onClick = onRetry) else Modifier)
                .testTag(item.testTag),
        ) {
            item.pending.photo?.let { photo ->
                val size = ChatPhoto.displaySize(photo.width, photo.height)
                LocalPhotoImage(photo, Modifier.size(size.width.dp, size.height.dp).alpha(if (failed) 1f else 0.6f))
                if (item.pending.body.isNotEmpty()) Spacer(Modifier.size(4.dp))
            }
            if (item.pending.body.isNotEmpty()) Bubble(mine = true) { Text(item.pending.body, color = XpenzesColors.text.copy(alpha = if (failed) 1f else 0.7f)) }
            Text(if (failed) str(R.string.not_sent_tap_to_retry) else str(R.string.sending),
                color = if (failed) XpenzesColors.danger else XpenzesColors.textMuted,
                style = MaterialTheme.typography.labelSmall, modifier = Modifier.padding(horizontal = 4.dp, vertical = 2.dp))
        }
    }
}

@Composable
private fun Composer(state: ChatUiState, vm: ChatViewModel, onSent: () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 12.dp, vertical = 8.dp)) {
        val error = when {
            state.tooLong -> str(R.string.messages_can_be_at_most_2000_characters)
            state.composerError == ComposerError.Offensive -> SafetyError.Offensive.message
            state.composerError == ComposerError.NoContact -> SafetyError.NoContact.message
            state.composerError == ComposerError.RateLimit -> str(R.string.youre_sending_messages_too_fast_wait_a_moment_and_try_again)
            state.composerError == ComposerError.CouldntUpdate -> str(R.string.couldnt_update_your_message)
            state.composerError == ComposerError.CouldntDelete -> str(R.string.couldnt_delete_your_message)
            state.composerError == ComposerError.CouldntReact -> str(R.string.couldnt_update_your_reaction)
            else -> null
        }
        MentionSuggestions(state.suggestions, vm::pickMention)
        val photo = state.photo
        if (state.editing == null && photo != null) PhotoPreview(photo, vm::removePhoto)
        val field = rememberComposerField(state.text, state.picks, state.editing?.id, vm::onText)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Bottom) {
            if (state.editing == null) PhotoButton(state.preparingPhoto, vm)
            OutlinedTextField(
                value = field.value,
                onValueChange = field.onChange,
                placeholder = { Text(str(R.string.message), color = XpenzesColors.text.copy(alpha = 0.38f)) },
                maxLines = 5,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                textStyle = MaterialTheme.typography.bodyLarge,
                shape = RoundedCornerShape(Radii.lg),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedContainerColor = XpenzesColors.fill, unfocusedContainerColor = XpenzesColors.fill,
                    focusedBorderColor = XpenzesColors.accent, unfocusedBorderColor = XpenzesColors.border,
                    focusedTextColor = XpenzesColors.text, unfocusedTextColor = XpenzesColors.text, cursorColor = XpenzesColors.accent,
                ),
                modifier = Modifier.weight(1f).testTag("chat_composer_field"),
            )
            if (state.editing != null) LinkButton(str(R.string.cancel), "chat_cancel_edit", vm::cancelEdit)
            Button(
                onClick = { onSent(); vm.submit() }, enabled = state.canSend, shape = RoundedCornerShape(Radii.md),
                colors = ButtonDefaults.buttonColors(containerColor = XpenzesColors.accent, contentColor = XpenzesColors.background,
                    disabledContainerColor = XpenzesColors.accent.copy(alpha = 0.4f), disabledContentColor = XpenzesColors.background),
                modifier = Modifier.testTag("chat_send"),
            ) { Text(str(if (state.editing != null) R.string.save else R.string.send)) }
        }
        // Under the field (group-chat.md, Composer).
        error?.let { Text(it, color = XpenzesColors.danger, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("chat_composer_error")) }
    }
}

/** The picked photo above the field, with its remove button (specs/chat-photos.md). */
@Composable
private fun PhotoPreview(photo: ChatPhotoDraft, onRemove: () -> Unit) {
    Box(Modifier.size(80.dp)) {
        LocalPhotoImage(photo, Modifier.align(Alignment.BottomStart).size(72.dp).testTag("chat_photo_preview"))
        IconButton(
            onClick = onRemove,
            modifier = Modifier.align(Alignment.TopEnd).size(28.dp).background(Color.Black.copy(alpha = 0.6f), CircleShape).testTag("chat_photo_remove"),
        ) { Icon(Icons.Filled.Close, contentDescription = str(R.string.remove_photo), tint = Color.White, modifier = Modifier.size(16.dp)) }
    }
}

/** "Add photo": the camera or the system photo picker (specs/chat-photos.md). */
@Composable
private fun PhotoButton(preparing: Boolean, vm: ChatViewModel) {
    val context = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    var alert by remember { mutableStateOf<Pair<String, String>?>(null) }
    fun attach(uri: android.net.Uri) {
        val app = context.applicationContext
        vm.attachPhoto(read = { ChatPhotoReader.read(app, uri) },
            onFailed = { alert = str(R.string.couldnt_open_photo) to str(R.string.that_photo_couldnt_be_loaded_try_another_one) })
    }

    val hasCamera = remember { context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY) }
    val cameraUri = remember {
        val file = File(File(context.cacheDir, "camera").apply { mkdirs() }, "chat.jpg")
        FileProvider.getUriForFile(context, "${context.packageName}.files", file)
    }
    val pickPhoto = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> uri?.let(::attach) }
    val takePhoto = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok -> if (ok) attach(cameraUri) }
    val askCamera = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) takePhoto.launch(cameraUri)
        else alert = str(R.string.camera_access_needed) to str(R.string.allow_camera_access_in_settings_to_take_photos)
    }

    Box {
        IconButton(onClick = { menu = true }, enabled = !preparing, modifier = Modifier.testTag("chat_photo_button")) {
            if (preparing) CircularProgressIndicator(color = XpenzesColors.accent, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
            else Icon(PhotoIcon, contentDescription = str(R.string.add_photo), tint = XpenzesColors.accent)
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, modifier = Modifier.exposeTestTags()) {
            if (hasCamera) DropdownMenuItem(text = { Text(str(R.string.take_photo)) }, modifier = Modifier.testTag("chat_photo_take"),
                onClick = { menu = false; askCamera.launch(Manifest.permission.CAMERA) })
            DropdownMenuItem(text = { Text(str(R.string.choose_photo)) }, modifier = Modifier.testTag("chat_photo_choose"),
                onClick = { menu = false; pickPhoto.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) })
        }
    }
    alert?.let { (title, message) ->
        AlertDialog(
            onDismissRequest = { alert = null }, title = { Text(title) }, text = { Text(message) },
            confirmButton = { TextButton(onClick = { alert = null }) { Text(str(R.string.ok)) } },
        )
    }
}
