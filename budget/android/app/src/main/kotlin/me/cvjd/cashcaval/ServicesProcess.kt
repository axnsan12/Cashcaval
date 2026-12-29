package me.cvjd.cashcaval

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Starts the process of the notification listener and the scan service, for one that Android keeps waiting.
 *
 * Android restarts the two after their process has ended, but it waits longer each time, up to hours. It starts them at
 * once when their process runs for another reason, and this receiver, which does nothing itself, is one.
 */
class ServicesProcess : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {}

    companion object {
        /** Does nothing while both services are off, so that their process never starts then. */
        fun start(context: Context) {
            if (!CashcavalScanService.isEnabled(context) && !CashcavalNotifications.hasAccess(context)) return
            context.sendBroadcast(
                Intent(context, ServicesProcess::class.java).addFlags(Intent.FLAG_RECEIVER_FOREGROUND),
            )
        }
    }
}
