package com.hoshizora.xpenzes.ui.components

import android.view.WindowManager
import androidx.activity.compose.LocalActivity
import androidx.compose.runtime.Composable
import androidx.lifecycle.compose.LifecycleResumeEffect

/**
 * For a screen that makes its own room for the keyboard with imePadding(). Without adjustResize the
 * system also pans the whole window up when a low field is tapped: the header leaves the screen and a
 * gap opens under the field until something is typed. Only while the screen is resumed, because
 * screens without imePadding() still rely on the pan; resuming follows navigation order, so a screen
 * that is leaving restores the mode before the next one changes it.
 */
@Composable
fun KeepWindowStill() {
    val window = LocalActivity.current?.window ?: return
    LifecycleResumeEffect(window) {
        val before = window.attributes.softInputMode
        // Deprecated for its resizing, which edge-to-edge windows ignore; it's still what turns the pan off.
        @Suppress("DEPRECATION")
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        onPauseOrDispose { window.setSoftInputMode(before) }
    }
}
