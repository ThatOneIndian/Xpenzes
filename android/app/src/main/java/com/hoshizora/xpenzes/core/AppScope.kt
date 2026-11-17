package com.hoshizora.xpenzes.core

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

/** Process-wide scope for cleanup that must outlive a screen (e.g. leaving a realtime channel). */
object AppScope : CoroutineScope by CoroutineScope(SupervisorJob() + Dispatchers.Default)
