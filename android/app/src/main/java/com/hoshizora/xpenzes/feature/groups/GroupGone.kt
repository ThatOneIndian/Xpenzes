package com.hoshizora.xpenzes.feature.groups

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.theme.XpenzesColors

/**
 * Why a group I had open is gone (specs/group-detail.md rule 9, specs/group-chat.md rule 20): it is
 * known to be deleted, or it is that or I'm out of it.
 */
enum class GroupGone { Deleted, NoAccess }

/** The server shows me no such group: it was deleted, or I'm not in it. */
class GroupNotVisibleException : Exception("group not visible")

/**
 * group-detail.md rule 9: why a load failed with [error], or null when the group isn't gone (or that
 * can't be told). An expired sign-in sees no groups either, so it takes an answer from
 * [wasDeleted], which only works signed in.
 */
internal suspend fun goneReason(error: Throwable, wasDeleted: suspend () -> Boolean): GroupGone? {
    if (error !is GroupNotVisibleException) return null
    return try {
        if (wasDeleted()) GroupGone.Deleted else GroupGone.NoAccess
    } catch (e: Exception) {
        if (e is kotlinx.coroutines.CancellationException) throw e
        null
    }
}

/** What a group's screen or chat shows instead of its content. Test tags: `<idPrefix>_closed`, `<idPrefix>_closed_back`. */
@Composable
fun GroupGoneNotice(reason: GroupGone, idPrefix: String, onLeave: () -> Unit) {
    Column(
        Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            str(if (reason == GroupGone.Deleted) R.string.this_group_was_deleted else R.string.this_group_was_deleted_or_youre_no_longer_in_it),
            color = XpenzesColors.text, textAlign = TextAlign.Center, modifier = Modifier.testTag("${idPrefix}_closed"),
        )
        LinkButton(str(R.string.back_to_groups), "${idPrefix}_closed_back", onLeave)
    }
}
