package com.hoshizora.xpenzes.feature.safety

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private const val MAX_DETAILS = 1000

/** Opens the report and block dialogs of [SafetyDialogs]. One per screen or sheet. */
@Stable
class SafetyActions {
    internal var reporting by mutableStateOf<ReportTarget?>(null)
    internal var blocking by mutableStateOf<SafetyPerson?>(null)

    fun report(target: ReportTarget) { reporting = target }
    fun block(person: SafetyPerson) { blocking = person }
}

/** The dialogs come with it; [onBlocked] runs after someone was blocked. */
@Composable
fun rememberSafetyActions(onBlocked: () -> Unit = {}): SafetyActions {
    val actions = remember { SafetyActions() }
    actions.reporting?.let { target ->
        ReportDialog(target, onBlock = { actions.reporting = null; actions.block(it) }, onDismiss = { actions.reporting = null })
    }
    actions.blocking?.let { person ->
        BlockDialog(person, onBlocked = { actions.blocking = null; onBlocked() }, onDismiss = { actions.blocking = null })
    }
    return actions
}

@Composable
private fun ReportDialog(target: ReportTarget, onBlock: (SafetyPerson) -> Unit, onDismiss: () -> Unit) {
    var reason by rememberSaveable { mutableStateOf<ReportReason?>(null) }
    var details by rememberSaveable { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var sent by rememberSaveable { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    if (sent) {
        val blocked by BlockStore.shared.ids.collectAsStateWithLifecycle()
        val person = target.person?.takeIf { it.id !in blocked }
        AlertDialog(
            modifier = Modifier.exposeTestTags().testTag("report_thanks"), onDismissRequest = onDismiss,
            title = { Text(str(R.string.thanks_for_telling_us)) },
            text = { Text(str(R.string.well_look_at_your_report_and_remove_anything_that_breaks_the)) },
            confirmButton = { TextButton(onClick = onDismiss, modifier = Modifier.testTag("report_done")) { Text(str(R.string.done)) } },
            dismissButton = person?.let { p ->
                { TextButton(onClick = { onBlock(p) }, modifier = Modifier.testTag("report_block")) { Text(str(R.string.block_n, p.name), color = XpenzesColors.danger) } }
            },
        )
        return
    }
    AlertDialog(
        modifier = Modifier.exposeTestTags().testTag("report_dialog"),
        onDismissRequest = { if (!sending) onDismiss() },
        title = { Text(str(R.string.why_are_you_reporting_this)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                ReportReason.entries.forEach { r ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                            .selectable(selected = reason == r, enabled = !sending, role = Role.RadioButton) { reason = r; error = null }
                            .testTag("report_reason_${r.code}"),
                    ) {
                        RadioButton(selected = reason == r, onClick = null, colors = RadioButtonDefaults.colors(selectedColor = XpenzesColors.accent))
                        Text(r.label, color = XpenzesColors.text, modifier = Modifier.padding(start = 12.dp))
                    }
                }
                OutlinedTextField(
                    value = details, onValueChange = { details = it.take(MAX_DETAILS) }, enabled = !sending, maxLines = 4,
                    placeholder = { Text(str(R.string.details_optional), color = XpenzesColors.textMuted) },
                    modifier = Modifier.fillMaxWidth().padding(top = 8.dp).testTag("report_details_field"),
                )
                error?.let { MessageText(it, isError = true, modifier = Modifier.padding(top = 8.dp), tag = "report_error") }
            }
        },
        confirmButton = {
            TextButton(
                enabled = reason != null && !sending, modifier = Modifier.testTag("report_send"),
                onClick = {
                    val chosen = reason ?: return@TextButton
                    sending = true
                    error = null
                    scope.launch {
                        try {
                            SupabaseSafetyApi.report(target, chosen, details)
                            sent = true
                        } catch (e: Throwable) {
                            if (e is CancellationException) throw e
                            error = SafetyError.from(e)?.message ?: str(R.string.couldnt_send_your_report_try_again)
                        } finally {
                            sending = false
                        }
                    }
                },
            ) { if (sending) Spinner() else Text(str(R.string.send_report)) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !sending, modifier = Modifier.testTag("report_cancel")) { Text(str(R.string.cancel)) }
        },
    )
}

@Composable
private fun BlockDialog(person: SafetyPerson, onBlocked: () -> Unit, onDismiss: () -> Unit) {
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        modifier = Modifier.exposeTestTags(),
        onDismissRequest = { if (!working) onDismiss() },
        title = { Text(str(R.string.block_n_2, person.name)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(str(R.string.you_wont_see_their_messages_or_comments_and_neither_of_you_c))
                error?.let { MessageText(it, isError = true, tag = "block_error") }
            }
        },
        confirmButton = {
            TextButton(
                enabled = !working, modifier = Modifier.testTag("block_confirm"),
                onClick = {
                    working = true
                    error = null
                    scope.launch {
                        try {
                            BlockStore.shared.block(person.id)
                            onBlocked()
                        } catch (e: Throwable) {
                            if (e is CancellationException) throw e
                            error = str(R.string.couldnt_block_n_try_again, person.name)
                        } finally {
                            working = false
                        }
                    }
                },
            ) { if (working) Spinner() else Text(str(R.string.block), color = XpenzesColors.danger) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !working, modifier = Modifier.testTag("block_cancel")) { Text(str(R.string.cancel)) }
        },
    )
}

@Composable
private fun Spinner() = CircularProgressIndicator(color = XpenzesColors.accent, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))

/** The "..." button on a person's row: Report and Block. */
@Composable
fun PersonMenuButton(person: SafetyPerson, actions: SafetyActions) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }, modifier = Modifier.testTag("person_menu_${person.id}")) {
            Icon(Icons.Filled.MoreVert, str(R.string.more_options), tint = XpenzesColors.textMuted)
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, modifier = Modifier.exposeTestTags()) {
            SafetyMenuItems("person_menu", ReportTarget.person(person), actions) { open = false }
        }
    }
}

/** Report and Block items of a menu; [tag] is the prefix of their test tags. */
@Composable
fun SafetyMenuItems(tag: String, target: ReportTarget, actions: SafetyActions, onChosen: () -> Unit) {
    DropdownMenuItem(text = { Text(str(R.string.report)) }, onClick = { onChosen(); actions.report(target) }, modifier = Modifier.testTag("${tag}_report"))
    target.person?.let { p ->
        DropdownMenuItem(text = { Text(str(R.string.block_n, p.name), color = XpenzesColors.danger) }, onClick = { onChosen(); actions.block(p) },
            modifier = Modifier.testTag("${tag}_block"))
    }
}

/** Settings > Blocked people. */
@Composable
fun BlockedPeopleScreen(onBack: () -> Unit) {
    var people by remember { mutableStateOf<List<BlockedPerson>?>(null) }
    var failed by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        failed = false
        try { people = BlockStore.shared.list() } catch (e: Throwable) { if (e is CancellationException) throw e; failed = true }
    }
    fun unblock(p: BlockedPerson, name: String) {
        if (working != null) return
        working = p.userId
        error = null
        scope.launch {
            try {
                BlockStore.shared.unblock(p.userId)
                people = people?.filterNot { it.userId == p.userId }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                error = str(R.string.couldnt_unblock_n_try_again, name)
            } finally {
                working = null
            }
        }
    }
    LaunchedEffect(Unit) { load() }

    Column(Modifier.fillMaxSize().testTag("blocked_people_screen")) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(4.dp)) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) { Icon(Icons.Filled.ArrowBack, str(R.string.back), tint = XpenzesColors.text) }
            Text(str(R.string.blocked_people), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 26.sp, color = XpenzesColors.text)
        }
        error?.let { MessageText(it, isError = true, modifier = Modifier.padding(horizontal = 20.dp), tag = "blocked_people_error") }
        val list = people
        when {
            failed -> Column(
                Modifier.fillMaxSize().padding(20.dp), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
            ) {
                Text(str(R.string.couldnt_load_blocked_people), color = XpenzesColors.danger, modifier = Modifier.testTag("blocked_people_error"))
                LinkButton(str(R.string.try_again), "blocked_people_retry", { scope.launch { load() } })
            }
            list == null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = XpenzesColors.accent) }
            list.isEmpty() -> Text(str(R.string.you_havent_blocked_anyone), color = XpenzesColors.textMuted, modifier = Modifier.padding(20.dp).testTag("blocked_people_empty"))
            else -> LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(20.dp)) {
                items(list, key = { it.userId }) { p ->
                    val name = p.fullName?.trim()?.takeIf { it.isNotEmpty() } ?: str(R.string.unknown)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md))
                            .padding(horizontal = 14.dp, vertical = 8.dp).testTag("blocked_person_${p.userId}"),
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(name, color = XpenzesColors.text, fontWeight = FontWeight.Medium)
                            p.username?.let { Text("@$it", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall) }
                        }
                        TextButton(onClick = { unblock(p, name) }, enabled = working == null, modifier = Modifier.testTag("unblock_${p.userId}")) {
                            if (working == p.userId) Spinner() else Text(str(R.string.unblock), color = XpenzesColors.accent)
                        }
                    }
                }
            }
        }
    }
}
