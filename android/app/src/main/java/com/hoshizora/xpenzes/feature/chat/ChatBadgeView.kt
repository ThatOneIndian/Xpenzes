package com.hoshizora.xpenzes.feature.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.strPlural
import com.hoshizora.xpenzes.ui.theme.XpenzesColors

/**
 * The unread badge (rule 9): nothing at 0, the count up to 99, "99+" above. The accessibility
 * label is the plural "{1} unread messages" with the real count (the server caps it at 100).
 */
@Composable
fun ChatUnreadBadge(count: Int, tag: String, modifier: Modifier = Modifier) {
    val text = ChatBadge.text(count) ?: return
    val label = strPlural(R.plurals.n_unread_messages, count)
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier.defaultMinSize(minWidth = 20.dp, minHeight = 20.dp)
            .background(XpenzesColors.danger, CircleShape).padding(horizontal = 6.dp)
            .testTag(tag).clearAndSetSemantics { contentDescription = label },
    ) {
        Text(text, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
    }
}
