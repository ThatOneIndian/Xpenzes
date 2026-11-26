package com.hoshizora.xpenzes.ui

import androidx.activity.compose.LocalActivity
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.ViewModelStoreOwner
import androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner
import androidx.lifecycle.viewmodel.compose.viewModel
import java.util.UUID

/** Holds one ViewModelStore per live [ScreenViewModelScope]; lives as long as the enclosing owner. */
class ScreenViewModelStores : ViewModel() {
    internal val stores = mutableMapOf<String, ViewModelStore>()

    override fun onCleared() {
        stores.values.forEach { it.clear() }
        stores.clear()
    }
}

/**
 * Gives `viewModel()` calls inside [content] their own store for this visit of the screen: kept
 * across configuration changes, cleared when the screen leaves composition. Without it a ViewModel
 * is scoped to the Activity and a later visit (e.g. Sign in after signing out) gets the old state.
 */
@Composable
fun ScreenViewModelScope(content: @Composable () -> Unit) {
    val visit = rememberSaveable { UUID.randomUUID().toString() }
    val holder: ScreenViewModelStores = viewModel()
    val activity = LocalActivity.current
    val owner = remember(visit) {
        val store = holder.stores.getOrPut(visit) { ViewModelStore() }
        object : ViewModelStoreOwner {
            override val viewModelStore = store
        }
    }
    DisposableEffect(visit) {
        onDispose {
            if (activity?.isChangingConfigurations != true) holder.stores.remove(visit)?.clear()
        }
    }
    CompositionLocalProvider(LocalViewModelStoreOwner provides owner, content = content)
}
