package me.cvjd.cashcaval

import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray

/**
 * Holds the links automation apps send to [UriReceiver] until Dart takes them.
 *
 * The queue lives in Cashcaval's private preferences, so links survive until Cashcaval next runs. Every
 * operation runs on the main thread (receivers and method channels both use it), so the queue
 * needs no locking. Dart checks each link again before it runs; this side only keeps out links
 * that cannot be Cashcaval's.
 */
object AutomationQueue {
    const val CHANNEL = "me.cvjd.cashcaval/automation"
    const val HOST = "cashcaval.cvjd.me"

    /** The longest link accepted, in characters. Dart applies the same limit. */
    const val MAX_LINK_LENGTH = 32768

    /** The most links the queue holds. Further links are refused until Dart takes them. */
    const val MAX_QUEUE = 100

    /** The actions that need no page; the receiver accepts only these. */
    val ROUTES = setOf("addTransaction", "correctTotalBalance")

    private const val PREFS = "cashcaval_automation"
    private const val KEY_ENABLED = "enabled"
    private const val KEY_QUEUE = "queue"

    private var channel: MethodChannel? = null
    private var channelMessenger: BinaryMessenger? = null

    /** The receiver's answer: whether the link was queued, and a short reason for the caller. */
    data class Verdict(val accepted: Boolean, val message: String)

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Returns whether the user turned on Automation Apps in Cashcaval's settings. */
    fun isEnabled(context: Context): Boolean = prefs(context).getBoolean(KEY_ENABLED, false)

    /** Returns why [link] cannot be queued, or null when it is a Cashcaval link with an allowed action. */
    fun problemWith(link: String?): String? {
        if (link.isNullOrBlank()) return "missing link"
        if (link.length > MAX_LINK_LENGTH) return "link too long"
        val uri = try {
            Uri.parse(link.trim())
        } catch (e: Exception) {
            return "not a Cashcaval link"
        }
        if (!"https".equals(uri.scheme, ignoreCase = true) ||
            !HOST.equals(uri.host, ignoreCase = true) ||
            uri.userInfo != null ||
            (uri.port != -1 && uri.port != 443)
        ) {
            return "not a Cashcaval link"
        }
        val segments = uri.pathSegments
        if (segments.size != 1 || segments[0] !in ROUTES) return "unsupported action"
        return null
    }

    /**
     * Queues [link] when Automation Apps is on and the link passes [problemWith], then tells a
     * running Cashcaval engine to take it.
     */
    fun offer(context: Context, link: String?): Verdict {
        if (!isEnabled(context)) return Verdict(false, "automation apps are off in Cashcaval")
        problemWith(link)?.let { return Verdict(false, it) }
        val queue = read(context)
        if (queue.size >= MAX_QUEUE) return Verdict(false, "queue full")
        queue.add(link!!.trim())
        write(context, queue)
        channel?.invokeMethod("linkQueued", null)
        return Verdict(true, "queued")
    }

    /** Connects the method channel of a starting Flutter engine. */
    fun attach(context: Context, messenger: BinaryMessenger) {
        val appContext = context.applicationContext
        val methodChannel = MethodChannel(messenger, CHANNEL)
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "setEnabled" -> {
                    val enabled = call.arguments as? Boolean ?: false
                    val editor = prefs(appContext).edit().putBoolean(KEY_ENABLED, enabled)
                    if (!enabled) editor.remove(KEY_QUEUE)
                    editor.apply()
                    result.success(null)
                }
                "take" -> {
                    val queue = read(appContext)
                    write(appContext, mutableListOf())
                    result.success(queue)
                }
                "requeue" -> {
                    val links = (call.arguments as? List<*>)?.filterIsInstance<String>() ?: listOf()
                    write(appContext, (links + read(appContext)).take(MAX_QUEUE).toMutableList())
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = methodChannel
        channelMessenger = messenger
    }

    /**
     * Disconnects the method channel of the engine behind [messenger] when it stops. Android may
     * destroy an old activity after the next one has started, so a newer engine's channel stays.
     */
    fun detach(messenger: BinaryMessenger) {
        if (channelMessenger !== messenger) return
        channel?.setMethodCallHandler(null)
        channel = null
        channelMessenger = null
    }

    private fun read(context: Context): MutableList<String> {
        val stored = prefs(context).getString(KEY_QUEUE, null) ?: return mutableListOf()
        return try {
            val array = JSONArray(stored)
            MutableList(array.length()) { array.getString(it) }
        } catch (e: Exception) {
            mutableListOf()
        }
    }

    private fun write(context: Context, queue: List<String>) {
        val editor = prefs(context).edit()
        if (queue.isEmpty()) editor.remove(KEY_QUEUE) else editor.putString(KEY_QUEUE, JSONArray(queue).toString())
        // Commits at once, so a link survives the process ending right after the broadcast.
        editor.commit()
    }
}
