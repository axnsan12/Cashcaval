package me.cvjd.cashcaval

import android.app.Notification
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import java.io.IOException

/**
 * Receives every notification on the phone while the user grants Cashcaval notification access, and hands the ones
 * Cashcaval may keep to [NotificationStore].
 *
 * Android binds the service whether or not the app runs, and binds it again after a reboot. It runs in a small process
 * of its own (AndroidManifest.xml), so that the app's process, with all of Flutter, can end while the service stays.
 * [NotificationIntake] stores what it hears and calls the app. The callbacks run on the main thread.
 */
class CashcavalNotificationListener : NotificationListenerService() {
    private val handler = Handler(Looper.getMainLooper())
    private val store by lazy { NotificationStore.open(this, STORE_WAIT_MILLIS) }
    private val appCall by lazy {
        NotificationCall(this, handler) {
            try {
                store.hasPending()
            } catch (e: IOException) {
                true
            }
        }
    }
    private val intake = NotificationIntake({ delay, action -> handler.postDelayed(action, delay) }) { appCall.call() }

    /** Whether the notifications in the shade are taken since Android connected the listener. */
    private var caughtUp = false

    override fun onListenerConnected() = catchUp()

    override fun onListenerDisconnected() {
        caughtUp = false
    }

    override fun onDestroy() {
        appCall.stop()
        super.onDestroy()
    }

    /**
     * Takes the notifications in the shade: the ones that came while the listener wasn't running, and the ones a setup
     * can pick from right after Cashcaval gains access. The queue can also hold some that an earlier process stored
     * without calling the app.
     */
    private fun catchUp() {
        caughtUp = true
        val active = try {
            activeNotifications.orEmpty()
        } catch (e: Exception) {
            // The listener disconnected again before the call.
            emptyArray()
        }
        val kept = active.filter { it.packageName != packageName && it.notification != null && skipReason(it) == null }
        intake.add(isWanted = true) {
            val posts = kept.associateBy { labelled(it).entry }
            for ((entry, received) in store.catchUp(kept.map(::labelled))) {
                if (received.allowed) NotificationDiagnostics.posted(this, posts.getValue(entry), received.label)
            }
            store.hasPending()
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null || sbn.packageName == packageName || sbn.notification == null) return
        if (!caughtUp) catchUp()
        val skipped = skipReason(sbn)
        if (skipped != null) {
            if (skipped != "skippedUnreadable" && isAllowed(sbn)) NotificationDiagnostics.posted(this, sbn, skipped)
            return
        }
        intake.add(isAllowed(sbn)) {
            val received = store.receive(labelled(sbn))
            if (received.allowed) NotificationDiagnostics.posted(this, sbn, received.label)
            received == Received.QUEUED
        }
    }

    override fun onNotificationRemoved(
        sbn: StatusBarNotification?,
        rankingMap: RankingMap?,
        reason: Int,
    ) {
        if (sbn == null || !isAllowed(sbn)) return
        NotificationDiagnostics.removed(this, sbn, reason)
    }

    private fun isAllowed(sbn: StatusBarNotification): Boolean = try {
        store.isAllowed(sbn.packageName)
    } catch (e: IOException) {
        false
    }

    private fun labelled(sbn: StatusBarNotification) = Labelled(
        NotificationEntry(
            sbn.key,
            sbn.packageName,
            sbn.postTime,
            titleOf(sbn.notification),
            textOf(sbn.notification),
        ),
    ) { labelOf(sbn.packageName, sbn.notification.extras ?: Bundle.EMPTY) }

    private fun titleOf(notification: Notification): String =
        notification.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()

    /** Returns the big text when the notification has one, else its text. */
    private fun textOf(notification: Notification): String {
        val extras = notification.extras ?: return ""
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
        return if (!bigText.isNullOrBlank()) bigText
            else extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
    }

    /** Returns why Cashcaval skips a notification, as the diagnostics name it, or null to keep it. */
    private fun skipReason(sbn: StatusBarNotification): String? = try {
        when {
            sbn.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0 -> "skippedGroupSummary"
            sbn.notification.flags and Notification.FLAG_ONGOING_EVENT != 0 -> "skippedOngoing"
            titleOf(sbn.notification).isBlank() && textOf(sbn.notification).isBlank() -> "skippedEmpty"
            else -> null
        }
    } catch (e: RuntimeException) {
        // The extras can hold an object of the posting app that this process can't read. A crash here would come back
        // with every connection, for as long as the notification is in the shade.
        "skippedUnreadable"
    }

    /**
     * Returns the name of the app that posted a notification. Package visibility hides most apps
     * from Cashcaval's package manager, so the application info the notification carries comes first.
     * The package manager comes next, and the package name last.
     */
    private fun labelOf(packageName: String, extras: Bundle): String {
        try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                extras.getParcelable(EXTRA_APP_INFO, ApplicationInfo::class.java)
            } else {
                @Suppress("DEPRECATION")
                extras.getParcelable(EXTRA_APP_INFO)
            }
            if (info != null && info.packageName == packageName) {
                val label = packageManager.getApplicationLabel(info).toString()
                if (label.isNotBlank()) return label
            }
        } catch (e: Exception) {
            // The notification carries no usable application info.
        }
        try {
            val info = packageManager.getApplicationInfo(packageName, 0)
            return packageManager.getApplicationLabel(info).toString()
        } catch (e: Exception) {
            // Hidden by package visibility, or uninstalled since.
        }
        return packageName
    }

    private companion object {
        /** The extra in which Notification.Builder stores the posting app's ApplicationInfo. */
        const val EXTRA_APP_INFO = "android.appInfo"

        /** How long a change waits for the app's process. [NotificationIntake] tries again after that. */
        const val STORE_WAIT_MILLIS = 500L
    }
}
