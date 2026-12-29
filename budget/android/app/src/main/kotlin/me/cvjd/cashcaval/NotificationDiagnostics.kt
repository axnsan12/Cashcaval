package me.cvjd.cashcaval

import android.app.Notification
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Logs what the listener sees of the allowed apps' notifications, for tracing duplicate or missing
 * rows. Each line of [FILE] is one JSON event: a post with every field that tells notifications
 * and their updates apart, and the store's outcome, or a removal with its reason.
 *
 * The log stays in the app's private files. [FILE] moves to [OLD_FILE] once it passes [MAX_BYTES],
 * so the log holds between one and two files' worth of the latest events. Dart reads both through
 * [read] and exports them with the drain log from the source page.
 *
 * The listener's process writes the log, and the app's reads and deletes it, so each takes the lock.
 */
object NotificationDiagnostics {
    private const val DIR = "diagnostics"
    private const val FILE = "notifications.jsonl"
    private const val OLD_FILE = "notifications.1.jsonl"
    private const val LOCK_FILE = "notifications.lock"
    private const val MAX_BYTES = 1L shl 20

    /** How long the listener waits for the lock before it leaves an event out, and how long the app waits. */
    private const val WRITE_WAIT_MILLIS = 200L
    private const val READ_WAIT_MILLIS = 3000L

    /** Logs a post of an allowed app, with the store's [outcome] (see [Received]). */
    fun posted(context: Context, sbn: StatusBarNotification, outcome: String) = append(context) {
        val notification = sbn.notification
        val extras = notification?.extras ?: Bundle.EMPTY
        val event = JSONObject()
            .put("at", System.currentTimeMillis())
            .put("event", "posted")
            .put("outcome", outcome)
            .put("package", sbn.packageName)
            .put("key", sbn.key)
            .put("notificationId", sbn.id)
            .put("tag", sbn.tag)
            .put("postTime", sbn.postTime)
            .put("groupKey", sbn.groupKey)
            .put("overrideGroupKey", sbn.overrideGroupKey)
            .put("clearable", sbn.isClearable)
        if (notification != null) {
            event
                .put("when", notification.`when`)
                .put("flags", notification.flags)
                .put("flagNames", JSONArray(flagNames(notification.flags)))
                .put("group", notification.group)
                .put("sortKey", notification.sortKey)
                .put("category", notification.category)
                .put("ticker", notification.tickerText?.toString())
                .put("actions", JSONArray(notification.actions.orEmpty().map { it.title?.toString() }))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                event.put("channel", notification.channelId)
            }
        }
        event.put("extras", extrasJson(extras))
    }

    /** Logs the removal of an allowed app's notification, with Android's [reason] code. */
    fun removed(context: Context, sbn: StatusBarNotification, reason: Int) = append(context) {
        JSONObject()
            .put("at", System.currentTimeMillis())
            .put("event", "removed")
            .put("package", sbn.packageName)
            .put("key", sbn.key)
            .put("postTime", sbn.postTime)
            .put("reason", reason)
            .put("reasonName", reasonName(reason))
    }

    /** Returns the logged events as JSON lines, oldest first. */
    fun read(context: Context): String = locked(context, READ_WAIT_MILLIS) { dir ->
        listOf(File(dir, OLD_FILE), File(dir, FILE))
            .filter { it.exists() }
            .joinToString("") { it.readText() }
    }

    /** Deletes the log. */
    fun clear(context: Context) {
        locked(context, READ_WAIT_MILLIS) { dir ->
            File(dir, OLD_FILE).delete()
            File(dir, FILE).delete()
        }
    }

    private fun append(context: Context, event: () -> JSONObject) {
        try {
            val line = event().toString()
            locked(context, WRITE_WAIT_MILLIS) { dir ->
                val file = File(dir, FILE)
                if (file.length() > MAX_BYTES) {
                    val old = File(dir, OLD_FILE)
                    old.delete()
                    file.renameTo(old)
                }
                appendLine(file, line)
            }
        } catch (e: Exception) {
            // A full disk, or extras that can't be read, lose the event, never the notification.
        }
    }

    private fun <T> locked(context: Context, waitMillis: Long, block: (File) -> T): T {
        val dir = File(context.filesDir, DIR)
        return ProcessLock(File(dir, LOCK_FILE)).withLock(waitMillis) { block(dir) }
    }

    /** Returns the text-bearing extras, plus the names of all extras. */
    private fun extrasJson(extras: Bundle): JSONObject {
        val json = JSONObject()
        for (key in TEXT_EXTRAS) {
            val value = extras.getCharSequence(key)?.toString() ?: continue
            json.put(key.removePrefix("android."), value)
        }
        extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)?.let { lines ->
            json.put("textLines", JSONArray(lines.map { it?.toString() }))
        }
        json.put("keys", JSONArray(extras.keySet().sorted()))
        return json
    }

    private val TEXT_EXTRAS = listOf(
        Notification.EXTRA_TITLE,
        Notification.EXTRA_TITLE_BIG,
        Notification.EXTRA_TEXT,
        Notification.EXTRA_BIG_TEXT,
        Notification.EXTRA_SUB_TEXT,
        Notification.EXTRA_INFO_TEXT,
        Notification.EXTRA_SUMMARY_TEXT,
    )

    private fun flagNames(flags: Int): List<String> = FLAG_NAMES.filter { (flag, _) ->
        flags and flag != 0
    }.map { it.second }

    private val FLAG_NAMES = listOf(
        Notification.FLAG_ONGOING_EVENT to "ongoing",
        Notification.FLAG_GROUP_SUMMARY to "groupSummary",
        Notification.FLAG_ONLY_ALERT_ONCE to "onlyAlertOnce",
        Notification.FLAG_AUTO_CANCEL to "autoCancel",
        Notification.FLAG_NO_CLEAR to "noClear",
        Notification.FLAG_FOREGROUND_SERVICE to "foregroundService",
        Notification.FLAG_LOCAL_ONLY to "localOnly",
        Notification.FLAG_INSISTENT to "insistent",
    )

    private fun reasonName(reason: Int): String = when (reason) {
        NotificationListenerService.REASON_CLICK -> "click"
        NotificationListenerService.REASON_CANCEL -> "cancel"
        NotificationListenerService.REASON_CANCEL_ALL -> "cancelAll"
        NotificationListenerService.REASON_ERROR -> "error"
        NotificationListenerService.REASON_PACKAGE_CHANGED -> "packageChanged"
        NotificationListenerService.REASON_USER_STOPPED -> "userStopped"
        NotificationListenerService.REASON_PACKAGE_BANNED -> "packageBanned"
        NotificationListenerService.REASON_APP_CANCEL -> "appCancel"
        NotificationListenerService.REASON_APP_CANCEL_ALL -> "appCancelAll"
        NotificationListenerService.REASON_LISTENER_CANCEL -> "listenerCancel"
        NotificationListenerService.REASON_LISTENER_CANCEL_ALL -> "listenerCancelAll"
        NotificationListenerService.REASON_GROUP_SUMMARY_CANCELED -> "groupSummaryCanceled"
        NotificationListenerService.REASON_GROUP_OPTIMIZATION -> "groupOptimization"
        NotificationListenerService.REASON_PACKAGE_SUSPENDED -> "packageSuspended"
        NotificationListenerService.REASON_PROFILE_TURNED_OFF -> "profileTurnedOff"
        NotificationListenerService.REASON_UNAUTOBUNDLED -> "unautobundled"
        NotificationListenerService.REASON_CHANNEL_BANNED -> "channelBanned"
        NotificationListenerService.REASON_SNOOZED -> "snoozed"
        NotificationListenerService.REASON_TIMEOUT -> "timeout"
        else -> "other"
    }
}
