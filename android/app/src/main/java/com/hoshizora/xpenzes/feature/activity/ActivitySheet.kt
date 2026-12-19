package com.hoshizora.xpenzes.feature.activity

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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Send
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.RelativeTime
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors

/**
 * The group's activity log (specs/activity-log.md), as a full-height sheet from group detail. The
 * ViewModel gets its own store so it goes away with the sheet (a sheet is not a navigation destination).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ActivitySheet(groupId: String, onDismiss: () -> Unit) {
    val store = remember(groupId) { ViewModelStore() }
    DisposableEffect(store) { onDispose { store.clear() } }
    val vm = remember(store) {
        ViewModelProvider.create(store, viewModelFactory { initializer { ActivityViewModel(groupId) } })[ActivityViewModel::class.java]
    }
    val state by vm.state.collectAsStateWithLifecycle()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(modifier = Modifier.exposeTestTags().testTag("group_activity_screen"), sheetState = sheetState,
        onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        ActivityContent(state, onDone = onDismiss, onRetry = vm::load, onLoadMore = vm::loadMore)
    }
}

@Composable
internal fun ActivityContent(state: ActivityUiState, onDone: () -> Unit, onRetry: () -> Unit, onLoadMore: () -> Unit) {
    Column(Modifier.fillMaxSize()) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp)) {
            Text(str(R.string.activity), color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            TextButton(onClick = onDone, modifier = Modifier.testTag("group_activity_done")) { Text(str(R.string.done), color = XpenzesColors.accent) }
        }
        when (state.phase) {
            ActivityUiState.Phase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = XpenzesColors.accent)
            }
            ActivityUiState.Phase.Error -> Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp),
                horizontalAlignment = Alignment.CenterHorizontally) {
                MessageText(str(R.string.couldnt_load_activity), isError = true, tag = "group_activity_error")
                LinkButton(str(R.string.try_again), "group_activity_retry", onRetry)
            }
            ActivityUiState.Phase.Loaded -> LazyColumn(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 32.dp),
                modifier = Modifier.fillMaxSize().testTag("group_activity_list"),
            ) {
                if (state.entries.isEmpty()) item {
                    Text(str(R.string.no_activity_yet), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.fillMaxWidth().padding(top = 40.dp).testTag("group_activity_empty"))
                }
                items(state.entries, key = { it.id }) { ActivityRowView(it) }
                if (state.moreFailed) item {
                    Column(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        MessageText(str(R.string.couldnt_load_activity), isError = true, tag = "group_activity_error")
                        LinkButton(str(R.string.try_again), "group_activity_retry", onLoadMore)
                    }
                } else if (state.hasMore) item {
                    Box(Modifier.fillMaxWidth().heightIn(min = 48.dp), contentAlignment = Alignment.Center) {
                        if (state.loadingMore) CircularProgressIndicator(color = XpenzesColors.accent, modifier = Modifier.size(24.dp))
                        else TextButton(onClick = onLoadMore, modifier = Modifier.testTag("group_activity_load_more")) {
                            Text(str(R.string.load_more), color = XpenzesColors.accent)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ActivityRowView(e: ActivityEntry) {
    val icon = ActivityLogic.icon(e)
    val color = when (icon) {
        ActivityLogic.Icon.Settlement -> XpenzesColors.success
        ActivityLogic.Icon.Deleted -> XpenzesColors.danger
        else -> XpenzesColors.accent
    }
    val sentence = ActivityLogic.sentence(e)
    val details = ActivityLogic.details(e)
    val time = RelativeTime.format(e.createdAt)
    Row(
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier.fillMaxWidth().background(XpenzesColors.surfaceRaised, RoundedCornerShape(Radii.md)).padding(12.dp)
            .clearAndSetSemantics {
                testTag = "group_activity_row_${e.id}"
                contentDescription = (listOf(sentence) + details + time).joinToString(". ")
            },
    ) {
        Box(Modifier.size(36.dp).background(color.copy(alpha = 0.1f), RoundedCornerShape(Radii.md)), contentAlignment = Alignment.Center) {
            Icon(icon.vector(), contentDescription = null, tint = color, modifier = Modifier.size(20.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(sentence, color = XpenzesColors.text, fontWeight = FontWeight.Medium, style = MaterialTheme.typography.bodyMedium)
            details.forEach { Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall) }
            Text(time, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
        }
    }
}

/** Rule 6, from material-icons-core (the extended set isn't a dependency). */
private fun ActivityLogic.Icon.vector(): ImageVector = when (this) {
    ActivityLogic.Icon.Added -> Icons.Filled.Add
    ActivityLogic.Icon.Edited -> Icons.Filled.Edit
    ActivityLogic.Icon.Deleted -> Icons.Filled.Delete
    ActivityLogic.Icon.Finalized -> Icons.Filled.CheckCircle
    ActivityLogic.Icon.Settlement -> Icons.Filled.Send
}
