package com.hoshizora.xpenzes.feature.mentions

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors

/** The chips under a comment or a chat bubble; tapping one toggles my reaction. Tags: `<tagPrefix>_<name>`. */
@Composable
fun ReactionChips(chips: List<ReactionChip>, tagPrefix: String, onTap: (ReactionEmoji) -> Unit, modifier: Modifier = Modifier) {
    if (chips.isEmpty()) return
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = modifier) {
        chips.forEach { chip ->
            val shape = RoundedCornerShape(50)
            Row(
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .background(if (chip.mine) XpenzesColors.accent.copy(alpha = 0.18f) else XpenzesColors.fill, shape)
                    .border(1.dp, if (chip.mine) XpenzesColors.accent else XpenzesColors.border, shape)
                    .clickable { onTap(chip.emoji) }
                    .semantics(mergeDescendants = true) {
                        contentDescription = "${chip.emoji.emoji} ${chip.count}"
                        selected = chip.mine
                    }
                    .padding(horizontal = 8.dp, vertical = 3.dp)
                    .testTag("${tagPrefix}_${chip.emoji.tagName}"),
            ) {
                Text(chip.emoji.emoji, style = MaterialTheme.typography.bodySmall)
                Text(chip.count.toString(), style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold,
                    color = if (chip.mine) XpenzesColors.accent else XpenzesColors.textMuted)
            }
        }
    }
}

/** The emoji row at the top of a long-press menu. */
@Composable
fun ReactionPickerRow(onPick: (ReactionEmoji) -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(2.dp), modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp)) {
        ReactionEmoji.entries.forEach { e ->
            Text(
                e.emoji,
                style = MaterialTheme.typography.titleLarge,
                modifier = Modifier.clickable { onPick(e) }.padding(6.dp).testTag("reaction_pick_${e.tagName}"),
            )
        }
    }
}

/** The suggestion list above a composer while "@query" is being typed. */
@Composable
fun MentionSuggestions(suggestions: List<MentionCandidate>, onPick: (MentionCandidate) -> Unit) {
    if (suggestions.isEmpty()) return
    val shape = RoundedCornerShape(Radii.md)
    Column(
        Modifier.fillMaxWidth().background(XpenzesColors.surfaceRaised, shape).border(1.dp, XpenzesColors.border, shape)
            .testTag("mention_suggestions"),
    ) {
        suggestions.forEach { c ->
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().clickable { onPick(c) }.padding(horizontal = 12.dp, vertical = 10.dp)
                    .testTag("mention_suggestion_${c.userId}"),
            ) {
                Text(c.fullName, color = XpenzesColors.text, style = MaterialTheme.typography.bodyMedium)
                if (!c.username.isNullOrEmpty()) {
                    Text("@${c.username}", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
}

/** A composer's field value, and what to call when the user types or moves the cursor. */
data class ComposerField(val value: TextFieldValue, val onChange: (TextFieldValue) -> Unit)

/**
 * The field value for a composer whose [text] lives in a ViewModel. A plain String field keeps the
 * cursor where it was when the ViewModel replaces the text, so after a pick the next letters landed
 * inside the name ("@pingJohn") and the mention was lost. Here the cursor goes to the end whenever
 * the picks or the edited item change; typing keeps it where the user put it.
 */
@Composable
fun rememberComposerField(text: String, picks: List<MentionPick>, editingId: Long?, onText: (String) -> Unit): ComposerField {
    var field by remember(picks, editingId) { mutableStateOf(TextFieldValue(text, TextRange(text.length))) }
    var lastText by remember(text) { mutableStateOf(text) }
    val value = field.copy(text = text)
    SideEffect { if (field != value) field = value }
    return ComposerField(value) { new ->
        field = new
        val changed = new.text != lastText
        lastText = new.text
        if (changed) onText(new.text)
    }
}

object MentionStyle {
    /**
     * The body with every `@<first name>` of a mentioned user in semibold: accent colour, or
     * underlined when [onAccent] (my own accent-coloured chat bubble).
     */
    fun annotated(body: String, names: List<String>, onAccent: Boolean = false, accent: Color = XpenzesColors.accent): AnnotatedString =
        buildAnnotatedString {
            append(body)
            val style = if (onAccent) SpanStyle(fontWeight = FontWeight.SemiBold, textDecoration = TextDecoration.Underline)
            else SpanStyle(fontWeight = FontWeight.SemiBold, color = accent)
            MentionText.ranges(body, names).forEach { r -> addStyle(style, r.first, r.last + 1) }
        }
}
