package com.hoshizora.xpenzes.ui.components

import android.view.Window
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.LocalActivity
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import java.util.WeakHashMap

/**
 * For a screen that makes its own room for the keyboard with imePadding(). Without adjustResize the
 * system also pans the whole window up when a low field is tapped: the header leaves the screen and a
 * gap opens under the field until something is typed. Only while the screen is the current one, because
 * screens without imePadding() still rely on the pan.
 *
 * Leaving the app is not leaving the screen: the mode stays, because the keyboard can come back with the
 * window before the screen resumes, and a window that can pan by then opens with its header cut off.
 * This also needs the mode written out in the manifest: see windowSoftInputMode there.
 */
@Composable
fun KeepWindowStill() {
    val activity = LocalActivity.current as? ComponentActivity ?: return
    val screen = LocalLifecycleOwner.current
    DisposableEffect(activity, screen) {
        val holder = Any()
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> StillWindows.hold(activity.window, holder)
                // The screen also pauses with the app; only navigation pauses it while the activity is resumed.
                Lifecycle.Event.ON_PAUSE ->
                    if (activity.lifecycle.currentState == Lifecycle.State.RESUMED) StillWindows.release(activity.window, holder)
                else -> Unit
            }
        }
        screen.lifecycle.addObserver(observer)
        onDispose {
            screen.lifecycle.removeObserver(observer)
            StillWindows.release(activity.window, holder)
        }
    }
}

/** Two screens can overlap while one replaces the other, so the mode is restored when the last one lets go. */
private object StillWindows {
    private class Held(val before: Int, val holders: MutableSet<Any> = mutableSetOf())

    private val held = WeakHashMap<Window, Held>()

    fun hold(window: Window, holder: Any) {
        held.getOrPut(window) { Held(window.attributes.softInputMode) }.holders += holder
        // Deprecated for its resizing, which edge-to-edge windows ignore; it's still what turns the pan off.
        @Suppress("DEPRECATION")
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
    }

    fun release(window: Window, holder: Any) {
        val entry = held[window] ?: return
        if (!entry.holders.remove(holder) || entry.holders.isNotEmpty()) return
        held.remove(window)
        window.setSoftInputMode(entry.before)
    }
}
