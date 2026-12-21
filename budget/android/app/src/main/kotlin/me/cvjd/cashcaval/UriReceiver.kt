package me.cvjd.cashcaval

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Takes Cashcaval links from automation apps (Tasker, MacroDroid, `adb shell am broadcast`) without
 * opening Cashcaval.
 *
 * The receiver is exported with no intent filter, so callers name it explicitly:
 * `me.cvjd.cashcaval/.UriReceiver`. The link comes in the string extra `uri`, or as the intent's data.
 * Any app can call an exported receiver, so it accepts links only while Automation Apps is on in
 * Cashcaval's settings, and only `https://cashcaval.cvjd.me/addTransaction` and `/correctTotalBalance`
 * links. It answers ordered broadcasts with RESULT_OK and "queued", or RESULT_CANCELED and the
 * reason. It never returns data from Cashcaval.
 */
class UriReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val verdict = try {
            AutomationQueue.offer(context, intent.getStringExtra(EXTRA_URI) ?: intent.dataString)
        } catch (e: Exception) {
            // A malformed extras bundle can throw while it is read.
            AutomationQueue.Verdict(false, "unreadable intent")
        }
        Log.i(TAG, "Automation link " + if (verdict.accepted) "queued" else "refused: " + verdict.message)
        if (isOrderedBroadcast) {
            setResult(
                if (verdict.accepted) Activity.RESULT_OK else Activity.RESULT_CANCELED,
                verdict.message,
                null,
            )
        }
    }

    companion object {
        const val EXTRA_URI = "uri"
        private const val TAG = "CashcavalUriReceiver"
    }
}
