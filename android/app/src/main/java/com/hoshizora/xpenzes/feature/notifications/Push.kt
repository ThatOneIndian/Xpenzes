package com.hoshizora.xpenzes.feature.notifications

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import com.hoshizora.xpenzes.MainActivity
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.l10n.str
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.tasks.await
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.util.UUID

/** Where a tapped push opens (specs/notifications.md P5, P13). */
sealed interface PushRoute {
    data object Notifications : PushRoute
    /** A tap on the balance widget (specs/balance-widget.md rule 8); never sent by a push. */
    data object Home : PushRoute
    data class Chat(val groupId: String) : PushRoute
    /** A comment push, before its notification row has been read (P13); see [resolve]. */
    data class Comment(val notificationId: Long, val groupId: String) : PushRoute
    /** The group's detail screen with this expense's sheet open (P13). */
    data class Expense(val groupId: String, val expenseId: Long) : PushRoute

    companion object {
        /**
         * `type == "chat_message"` (or `"chat_mention"`, specs/reactions-mentions.md M8) with a valid
         * `group_id` opens that chat; `comment` with a numeric
         * `notification_id` and a valid `group_id` opens the expense (after a lookup); anything else
         * (including a malformed chat or comment push) opens Notifications.
         */
        fun from(data: Map<String, String?>): PushRoute {
            val gid = uuidOrNull(data["group_id"]) ?: return Notifications
            return when (data["type"]) {
                "chat_message", "chat_mention" -> Chat(gid)
                "comment" -> data["notification_id"]?.takeIf { NUMBER.matches(it) }?.toLongOrNull()
                    ?.let { Comment(it, gid) } ?: Notifications
                else -> Notifications
            }
        }

        /** A push intent carries `from_push` (our own foreground notification) or FCM's `google.message_id`. */
        fun from(intent: Intent?): PushRoute? {
            val extras = intent?.extras ?: return null
            val isPush = extras.getBoolean(EXTRA_FROM_PUSH, false) || extras.containsKey("google.message_id")
            if (!isPush) return null
            return from(mapOf("type" to extras.getString("type"), "group_id" to extras.getString("group_id"),
                "notification_id" to extras.getString("notification_id")))
        }

        /**
         * P13: a comment push becomes the expense its notification row points at; no row, no usable
         * target, or a failed read means Notifications. Other routes are returned unchanged.
         */
        suspend fun resolve(route: PushRoute, lookup: suspend (Long) -> CommentTarget?): PushRoute {
            if (route !is Comment) return route
            val target = try { lookup(route.notificationId) } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                null
            } ?: return Notifications
            return Expense(target.groupId, target.expenseId)
        }

        /** The lowercase uuid, or null when [raw] isn't one. */
        internal fun uuidOrNull(raw: String?): String? =
            raw?.takeIf { runCatching { UUID.fromString(it) }.getOrNull()?.toString() == it.lowercase() }?.lowercase()

        private val NUMBER = Regex("[0-9]{1,18}")
        const val EXTRA_FROM_PUSH = "from_push"
    }
}

/** The expense a comment notification points at (specs/notifications.md P13). */
data class CommentTarget(val groupId: String, val expenseId: Long) {
    companion object {
        /** Only `comment` / `comment_mention` rows whose params carry a valid `group_id` and a whole-number `expense_id`. */
        fun from(kind: String?, params: JsonObject?): CommentTarget? {
            if ((kind != "comment" && kind != "comment_mention") || params == null) return null
            val gid = (params["group_id"] as? JsonPrimitive)?.takeIf { it.isString }?.content
                ?.let(PushRoute::uuidOrNull) ?: return null
            val eid = (params["expense_id"] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull ?: return null
            return CommentTarget(gid, eid)
        }
    }
}

/** The route of the last tapped push, waiting for the main tabs (also after a cold start). */
object PushRouter {
    private val _pending = MutableStateFlow<PushRoute?>(null)
    val pending: StateFlow<PushRoute?> = _pending.asStateFlow()

    fun received(route: PushRoute) { _pending.value = route }

    /** Returns the route once, clearing it. */
    fun take(): PushRoute? = _pending.value.also { _pending.value = null }
}

/**
 * FCM token registration (P2, P3). One row per token on the server; saved again whenever the user
 * or the token changes. [save] / [remove] / [fetchToken] are swapped in tests.
 */
object PushRegistry {
    @Volatile internal var save: suspend (String) -> Unit = { token ->
        Backend.client.postgrest.rpc("register_push_token", buildJsonObject {
            put("p_token", token); put("p_platform", "android"); put("p_apns_env", JsonNull)
        })
    }
    @Volatile internal var remove: suspend (String) -> Unit = { token ->
        Backend.client.postgrest.rpc("unregister_push_token", buildJsonObject { put("p_token", token) })
    }
    /** Null when Firebase isn't set up (no google-services.json) or Play services are missing. */
    @Volatile internal var fetchToken: suspend () -> String? = {
        runCatching { FirebaseMessaging.getInstance().token.await() }.getOrNull()
    }

    private val lock = Mutex()
    private var token: String? = null
    private var userId: String? = null
    private var registered: Pair<String, String>? = null

    /** The user reached the main tabs (after the permission prompt, if any). */
    suspend fun signedIn(userId: String) {
        lock.withLock { this.userId = userId }
        val t = token ?: fetchToken()
        if (t != null) onNewToken(t) else lock.withLock { saveIfNeeded() }
    }

    suspend fun onNewToken(newToken: String) = lock.withLock {
        token = newToken
        saveIfNeeded()
    }

    suspend fun signedOut() = lock.withLock {
        userId = null
        registered = null
    }

    /** P3: call before ending the session, while requests are still authorized. */
    suspend fun unregister() = lock.withLock {
        val t = token ?: return@withLock
        runCatching { remove(t) }
        registered = null
    }

    private suspend fun saveIfNeeded() {
        val t = token ?: return
        val u = userId ?: return
        if (registered == (t to u)) return
        runCatching { save(t) }.onSuccess { registered = t to u }
    }

    /** Tests only. */
    internal fun reset() {
        token = null; userId = null; registered = null
    }
}

/** P1: ask once, after full sign-in, on Android 13+; older versions need no prompt. */
object PushPermission {
    enum class Action { Ask, Register, Skip }

    fun decide(sdk: Int, granted: Boolean, askedBefore: Boolean): Action = when {
        sdk < Build.VERSION_CODES.TIRAMISU || granted -> Action.Register
        askedBefore -> Action.Skip
        else -> Action.Ask
    }

    fun decide(context: Context): Action = decide(
        Build.VERSION.SDK_INT,
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED,
        prefs(context).getBoolean(KEY_ASKED, false),
    )

    fun markAsked(context: Context) = prefs(context).edit().putBoolean(KEY_ASKED, true).apply()

    private fun prefs(context: Context) = context.getSharedPreferences("xpenzes_push", Context.MODE_PRIVATE)
    private const val KEY_ASKED = "permission_asked"
}

/** The "default" channel (P6) and the notification shown while the app is open (P4). */
object PushNotifications {
    const val CHANNEL_ID = "default"
    /** Messages without a tag must not replace each other. */
    private val untagged = java.util.concurrent.atomic.AtomicInteger()

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, str(R.string.notifications), NotificationManager.IMPORTANCE_HIGH)
        )
    }

    fun show(context: Context, title: String, body: String, data: Map<String, String>, tag: String?) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        ensureChannel(context)
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(PushRoute.EXTRA_FROM_PUSH, true)
            data.forEach { (k, v) -> putExtra(k, v) }
        }
        val pending = PendingIntent.getActivity(
            context, (tag ?: title).hashCode(), intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build()
        context.getSystemService(NotificationManager::class.java)?.notify(tag, if (tag == null) untagged.incrementAndGet() else 0, notification)
    }
}

/** Receives FCM tokens and messages. In the background the system shows `notification` messages itself. */
class XpenzesMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        AppScope.launch { PushRegistry.onNewToken(token) }
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val n = message.notification ?: return
        PushNotifications.show(
            this, n.title ?: applicationInfo.loadLabel(packageManager).toString(), n.body ?: return,
            message.data, n.tag ?: message.data["group_id"],
        )
    }
}
