package com.hoshizora.xpenzes.ui.components

import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.widget.BalanceWidget
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.time.Instant

/** A screen is showing data an earlier run saved; [failed] once loading fresh data didn't work (specs/saved-data.md). */
data class SavedState(val savedAt: Instant, val failed: Boolean = false)

/** The small top bar spinner while fresh data loads behind the saved data. */
@Composable
fun SavedDataSpinner(saved: SavedState?) {
    if (saved == null || saved.failed) return
    val label = str(R.string.updating)
    CircularProgressIndicator(
        color = XpenzesColors.textMuted,
        strokeWidth = 2.dp,
        modifier = Modifier.padding(horizontal = 8.dp).size(16.dp).testTag("saved_data_updating").semantics { contentDescription = label },
    )
}

/** "Couldn't update. Last updated 3:45 PM." */
@Composable
fun SavedDataNotice(saved: SavedState?) {
    if (saved?.failed != true) return
    val time = BalanceWidget.updatedText(LocalContext.current, saved.savedAt)
    MessageText(str(R.string.couldnt_update_last_updated_n, time), isError = false, tag = "saved_data_notice")
}
