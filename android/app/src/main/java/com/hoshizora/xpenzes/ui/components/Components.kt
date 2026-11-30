package com.hoshizora.xpenzes.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.ui.unit.sp

/** Shared building blocks styled from the design tokens. Feature screens compose these. */

@Composable
fun XTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    tag: String,
    modifier: Modifier = Modifier,
    isPassword: Boolean = false,
    keyboardType: KeyboardType = KeyboardType.Text,
) {
    OutlinedTextField(
        value = value,
        onValueChange = onValueChange,
        placeholder = { Text(placeholder, color = XpenzesColors.text.copy(alpha = 0.38f)) },
        singleLine = true,
        visualTransformation = if (isPassword) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardOptions = KeyboardOptions(keyboardType = if (isPassword) KeyboardType.Password else keyboardType),
        textStyle = MaterialTheme.typography.bodyLarge,
        shape = RoundedCornerShape(Radii.md),
        colors = OutlinedTextFieldDefaults.colors(
            focusedContainerColor = XpenzesColors.fill,
            unfocusedContainerColor = XpenzesColors.fill,
            focusedBorderColor = XpenzesColors.accent,
            unfocusedBorderColor = XpenzesColors.border,
            focusedTextColor = XpenzesColors.text,
            unfocusedTextColor = XpenzesColors.text,
            cursorColor = XpenzesColors.accent,
        ),
        modifier = modifier.fillMaxWidth().testTag(tag),
    )
}

/**
 * [XTextField] for callers that need the cursor (e.g. a key that inserts text must leave the cursor
 * after it). Same look.
 */
@Composable
fun XTextField(
    value: TextFieldValue,
    onValueChange: (TextFieldValue) -> Unit,
    placeholder: String,
    tag: String,
    modifier: Modifier = Modifier,
    keyboardType: KeyboardType = KeyboardType.Text,
) {
    OutlinedTextField(
        value = value,
        onValueChange = onValueChange,
        placeholder = { Text(placeholder, color = XpenzesColors.text.copy(alpha = 0.38f)) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = keyboardType),
        textStyle = MaterialTheme.typography.bodyLarge,
        shape = RoundedCornerShape(Radii.md),
        colors = OutlinedTextFieldDefaults.colors(
            focusedContainerColor = XpenzesColors.fill,
            unfocusedContainerColor = XpenzesColors.fill,
            focusedBorderColor = XpenzesColors.accent,
            unfocusedBorderColor = XpenzesColors.border,
            focusedTextColor = XpenzesColors.text,
            unfocusedTextColor = XpenzesColors.text,
            cursorColor = XpenzesColors.accent,
        ),
        modifier = modifier.fillMaxWidth().testTag(tag),
    )
}

@Composable
fun PrimaryButton(
    title: String,
    tag: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    isLoading: Boolean = false,
    enabled: Boolean = true,
) {
    Button(
        onClick = onClick,
        enabled = enabled && !isLoading,
        shape = RoundedCornerShape(Radii.md),
        colors = ButtonDefaults.buttonColors(
            containerColor = XpenzesColors.accent,
            contentColor = XpenzesColors.background,
            disabledContainerColor = XpenzesColors.accent.copy(alpha = 0.4f),
            disabledContentColor = XpenzesColors.background,
        ),
        modifier = modifier.fillMaxWidth().height(52.dp).testTag(tag),
    ) {
        Box(contentAlignment = Alignment.Center) {
            Text(
                title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.alpha(if (isLoading) 0f else 1f),
            )
            if (isLoading) CircularProgressIndicator(color = XpenzesColors.background, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
        }
    }
}

@Composable
fun LinkButton(title: String, tag: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    TextButton(onClick = onClick, modifier = modifier.testTag(tag)) {
        Text(title, color = XpenzesColors.accent, style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
fun MessageText(text: String, isError: Boolean, modifier: Modifier = Modifier, tag: String? = null) {
    Text(
        text,
        color = if (isError) XpenzesColors.danger else XpenzesColors.textMuted,
        style = MaterialTheme.typography.bodySmall,
        textAlign = TextAlign.Center,
        modifier = modifier.fillMaxWidth().testTag(tag ?: if (isError) "error_message" else "info_message"),
    )
}

@Composable
fun ScreenTitle(title: String, subtitle: String? = null) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 40.sp,
            color = XpenzesColors.text, textAlign = TextAlign.Center)
        if (subtitle != null) {
            Text(subtitle, fontStyle = FontStyle.Italic, fontWeight = FontWeight.Light, fontSize = FontSizes.bodyLarge,
                color = XpenzesColors.textMuted, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyLarge)
        }
    }
}

@Composable
fun LogoMark() {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(64.dp)
            .background(XpenzesColors.accent.copy(alpha = 0.1f), RoundedCornerShape(Radii.lg))
            .border(1.dp, XpenzesColors.accent.copy(alpha = 0.2f), RoundedCornerShape(Radii.lg)),
    ) { Text("💸", fontSize = 32.sp) }
}

/**
 * Makes testTags inside a popup (bottom sheet, dialog, dropdown) visible to UiAutomator as
 * resource-ids. Popups open their own window, so the flag on AppRoot's root doesn't reach them.
 */
fun Modifier.exposeTestTags(): Modifier = semantics { testTagsAsResourceId = true }
