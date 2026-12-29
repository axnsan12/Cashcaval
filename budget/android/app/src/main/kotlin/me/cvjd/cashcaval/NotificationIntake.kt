package me.cvjd.cashcaval

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.util.Log
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout

/**
 * Brings what the listener hears into the store, in the order it came, and calls the app's process when the queue has
 * something for it. A change that the store refuses, because the disk is full or the app's process keeps the lock,
 * waits here with everything behind it and is tried again. When the process ends meanwhile, the store doesn't know
 * the waiting notifications, so [NotificationStore.catchUp] takes them from the shade.
 *
 * Everything here runs on one thread, the one of [later].
 */
class NotificationIntake(
    private val later: (delayMillis: Long, action: () -> Unit) -> Unit,
    private val callApp: () -> Unit,
) {
    private class Waiting(val isWanted: Boolean, val change: () -> Boolean)

    private val waiting = ArrayDeque<Waiting>()
    private var failures = 0

    /**
     * Runs [change], which changes the store and returns whether the queue has something new. When too many wait, the
     * oldest of those that aren't [isWanted] by a source goes first.
     */
    fun add(isWanted: Boolean, change: () -> Boolean) {
        if (waiting.size >= NotificationStore.MAX_QUEUE) {
            waiting.removeAt(waiting.indexOfFirst { !it.isWanted }.coerceAtLeast(0))
        }
        waiting.addLast(Waiting(isWanted, change))
        if (failures == 0) work()
    }

    private fun work() {
        var queued = false
        while (true) {
            val next = waiting.firstOrNull() ?: break
            try {
                if (next.change()) queued = true
            } catch (e: IOException) {
                Log.w(TAG, "The store took no notification, ${waiting.size} wait", e)
                later(minOf(FIRST_RETRY_MILLIS shl minOf(failures++, 10), LONGEST_RETRY_MILLIS), ::work)
                // Android can have frozen the app's process while it holds the lock. The call wakes it up.
                if (e is LockTimeoutException) queued = true
                break
            } catch (e: RuntimeException) {
                Log.e(TAG, "A notification can't be stored", e)
            }
            failures = 0
            waiting.removeFirst()
        }
        if (queued) callApp()
    }

    private companion object {
        const val TAG = "CashcavalNotifications"
        const val FIRST_RETRY_MILLIS = 2000L
        const val LONGEST_RETRY_MILLIS = 600_000L
    }
}

/**
 * Calls the app's process to take the queue, and starts that process when it isn't running. [NotificationQueueReceiver]
 * confirms the call once a job for the queue is stored. Without that, the call is repeated while [hasPending].
 */
class NotificationCall(
    private val context: Context,
    private val handler: Handler,
    private val hasPending: () -> Boolean,
) {
    private var failures = 0
    private val again = Runnable { if (hasPending()) call() }

    fun call() {
        handler.removeCallbacks(again)
        val intent = Intent(context, NotificationQueueReceiver::class.java).addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
        val confirmed = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (resultCode == Activity.RESULT_OK) {
                    failures = 0
                    return
                }
                val seconds = minOf(FIRST_RETRY_SECONDS shl minOf(failures++, 10), LONGEST_RETRY_SECONDS)
                Log.w(TAG, "The app didn't confirm, next call in $seconds s")
                handler.removeCallbacks(again)
                handler.postDelayed(again, TimeUnit.SECONDS.toMillis(seconds))
            }
        }
        context.sendOrderedBroadcast(intent, null, confirmed, handler, Activity.RESULT_CANCELED, null, null)
    }

    fun stop() = handler.removeCallbacks(again)

    private companion object {
        const val TAG = "CashcavalNotifications"
        const val FIRST_RETRY_SECONDS = 10L
        const val LONGEST_RETRY_SECONDS = 600L
    }
}

/**
 * Takes the call of [NotificationCall] in the app's process. An open app drains the queue at once. The job is enqueued
 * all the same, because Android can end or freeze an app that the user has left before it has drained the queue. The
 * job then does it, and it ends at once when nothing is left.
 */
class NotificationQueueReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        CashcavalNotifications.tellApp()
        val app = context.applicationContext
        val call = goAsync()
        scope.launch {
            try {
                withTimeout(TIMEOUT_MILLIS) { CashcavalBackground.enqueueNotificationDrain(app) }
                call.resultCode = Activity.RESULT_OK
            } catch (e: Exception) {
                Log.w(TAG, "The job for the notifications can't be enqueued", e)
            } finally {
                call.finish()
            }
        }
    }

    private companion object {
        const val TAG = "CashcavalNotifications"

        /** Android gives a receiver of a foreground broadcast ten seconds. */
        const val TIMEOUT_MILLIS = 8000L
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    }
}
