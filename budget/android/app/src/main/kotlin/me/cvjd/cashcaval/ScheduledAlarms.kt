package me.cvjd.cashcaval

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Tells Dart whether the alarms flutter_local_notifications set for scheduled notifications still
 * exist, so Cashcaval can skip scheduling notifications that are already scheduled.
 */
class ScheduledAlarms(context: Context, messenger: BinaryMessenger) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "intact" -> {
                    val ids = (call.argument<List<*>>("ids") ?: listOf<Any>())
                        .filterIsInstance<Number>()
                        .map { it.toInt() }
                    val since = call.argument<Number>("since")?.toLong() ?: 0L
                    result.success(intact(appContext, ids, since))
                }
                else -> result.notImplemented()
            }
        }
    }

    fun detach() {
        channel.setMethodCallHandler(null)
    }

    companion object {
        const val CHANNEL = "me.cvjd.cashcaval/alarms"

        /**
         * Returns whether each notification in [ids] still has the alarm the plugin set for it.
         *
         * The plugin's alarm intents differ only in their request code, the notification id, so a
         * lookup that creates nothing finds the intent of a notification that is still scheduled.
         * Reinstalls and cleared data leave no intents. A force stop removes the alarms but may
         * leave the intents, so from Android 11 a stop by the user at [sinceMillis] or later counts
         * as lost alarms. Older versions report no stops, and only the intents count.
         */
        fun intact(context: Context, ids: List<Int>, sinceMillis: Long): Boolean {
            if (stoppedByUserSince(context, sinceMillis)) return false
            val intent = Intent(context, ScheduledNotificationReceiver::class.java)
            val flags = PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
            return ids.all { PendingIntent.getBroadcast(context, it, intent, flags) != null }
        }

        /**
         * Returns whether the user stopped Cashcaval at [sinceMillis] or later. Android reports force
         * stops and tasks removed from Recents with the same reason, so both count.
         */
        private fun stoppedByUserSince(context: Context, sinceMillis: Long): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
            val activityManager = context.getSystemService(ActivityManager::class.java)
                ?: return true
            return activityManager.getHistoricalProcessExitReasons(null, 0, 0).any {
                it.reason == ApplicationExitInfo.REASON_USER_REQUESTED &&
                    it.timestamp >= sinceMillis
            }
        }
    }
}
